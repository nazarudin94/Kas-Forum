import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import webpush from 'npm:web-push@3.6.7'

type JsonRecord = Record<string, unknown>

type FcmServiceAccount = {
  project_id: string
  client_email: string
  private_key: string
  token_uri?: string
}

type PushSubscriptionRow = {
  id: number
  platform: string | null
  endpoint: string
  p256dh: string | null
  auth: string | null
  fcm_token: string | null
}

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function timingSafeEqualText(a: string, b: string): Promise<boolean> {
  const encoder = new TextEncoder()
  const [hashA, hashB] = await Promise.all([
    crypto.subtle.digest('SHA-256', encoder.encode(a)),
    crypto.subtle.digest('SHA-256', encoder.encode(b)),
  ])
  const bytesA = new Uint8Array(hashA)
  const bytesB = new Uint8Array(hashB)
  let diff = 0
  for (let i = 0; i < bytesA.length; i += 1) {
    diff |= bytesA[i] ^ bytesB[i]
  }
  return diff === 0
}

function base64UrlEncode(input: Uint8Array | string): string {
  const bytes = typeof input === 'string' ? new TextEncoder().encode(input) : input
  let binary = ''
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const normalized = pem.replace(/\\n/g, '\n')
  const base64 = normalized
    .replace(/-----BEGIN [^-]+-----/g, '')
    .replace(/-----END [^-]+-----/g, '')
    .replace(/\s+/g, '')
  const binary = atob(base64)
  const buffer = new ArrayBuffer(binary.length)
  const bytes = new Uint8Array(buffer)
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i)
  }
  return buffer
}

function parseFcmServiceAccount(raw: string | undefined): FcmServiceAccount | null {
  if (!raw || !raw.trim()) return null
  try {
    const parsed = JSON.parse(raw)
    if (
      isRecord(parsed) &&
      typeof parsed.project_id === 'string' &&
      typeof parsed.client_email === 'string' &&
      typeof parsed.private_key === 'string'
    ) {
      return {
        project_id: parsed.project_id,
        client_email: parsed.client_email,
        private_key: parsed.private_key,
        token_uri: typeof parsed.token_uri === 'string'
          ? parsed.token_uri
          : 'https://oauth2.googleapis.com/token',
      }
    }
  } catch (err) {
    console.error('FCM_SERVICE_ACCOUNT_JSON tidak valid:', err)
  }
  return null
}

async function getFcmAccessToken(account: FcmServiceAccount): Promise<string> {
  const now = Math.floor(Date.now() / 1000)
  const tokenUri = account.token_uri ?? 'https://oauth2.googleapis.com/token'
  const header = base64UrlEncode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))
  const claims = base64UrlEncode(
    JSON.stringify({
      iss: account.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: tokenUri,
      iat: now,
      exp: now + 3600,
    }),
  )
  const signingInput = `${header}.${claims}`

  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToArrayBuffer(account.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  )
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    key,
    new TextEncoder().encode(signingInput),
  )
  const jwt = `${signingInput}.${base64UrlEncode(new Uint8Array(signature))}`

  const response = await fetch(tokenUri, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: jwt,
    }),
  })
  if (!response.ok) {
    const errText = await response.text()
    throw new Error(`Gagal mengambil access token FCM (${response.status}): ${errText}`)
  }
  const data = (await response.json()) as { access_token?: string }
  if (!data.access_token) {
    throw new Error('Response OAuth2 FCM tidak berisi access_token.')
  }
  return data.access_token
}

function isFcmUnregisteredError(status: number, text: string): boolean {
  if (status === 404 || status === 410) return true
  return text.includes('UNREGISTERED') || text.includes('registration-token-not-registered')
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') {
    return jsonResponse({ message: 'Method tidak diizinkan.' }, 405)
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  const pushSecret = Deno.env.get('WEB_PUSH_SECRET')
  const vapidPublicKey = Deno.env.get('VAPID_PUBLIC_KEY')
  const vapidPrivateKey = Deno.env.get('VAPID_PRIVATE_KEY')
  const vapidSubject = Deno.env.get('VAPID_SUBJECT') ?? 'mailto:admin@kaskita.invalid'
  const fcmAccount = parseFcmServiceAccount(Deno.env.get('FCM_SERVICE_ACCOUNT_JSON'))

  if (!supabaseUrl || !serviceRoleKey || !pushSecret) {
    return jsonResponse({ message: 'Konfigurasi Push Notification belum lengkap.' }, 500)
  }

  const hasWebPushConfig = Boolean(vapidPublicKey && vapidPrivateKey)
  if (!hasWebPushConfig && !fcmAccount) {
    return jsonResponse({ message: 'VAPID maupun FCM belum dikonfigurasi.' }, 500)
  }

  const providedSecret = request.headers.get('x-push-secret') ?? ''
  if (!providedSecret || !(await timingSafeEqualText(providedSecret, pushSecret))) {
    return jsonResponse({ message: 'Akses tidak diizinkan.' }, 401)
  }

  try {
    let rawBody: unknown
    try {
      rawBody = await request.json()
    } catch {
      return jsonResponse({ message: 'Format JSON tidak valid.' }, 400)
    }
    if (!isRecord(rawBody) || typeof rawBody.userId !== 'string') {
      return jsonResponse({ message: 'Payload notifikasi tidak valid.' }, 400)
    }

    const userId = rawBody.userId.trim()
    const title = typeof rawBody.title === 'string' && rawBody.title.trim()
      ? rawBody.title.trim().slice(0, 140)
      : 'KasKita'
    const body = typeof rawBody.body === 'string' && rawBody.body.trim()
      ? rawBody.body.trim().slice(0, 500)
      : 'Ada pemberitahuan baru untuk Anda.'
    const tag = typeof rawBody.tag === 'string' && rawBody.tag.trim()
      ? rawBody.tag.trim().slice(0, 120)
      : 'kaskita-notification'
    const url = typeof rawBody.url === 'string' && rawBody.url.startsWith('/')
      ? rawBody.url
      : '/'

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema: 'public' },
    })

    const { data: subscriptions, error: queryError } = await adminClient
      .from('push_subscriptions')
      .select('id, platform, endpoint, p256dh, auth, fcm_token')
      .eq('user_id', userId)
    if (queryError) throw queryError

    const rows = (subscriptions ?? []) as PushSubscriptionRow[]
    if (!rows.length) {
      return jsonResponse({ sent: 0, removed: 0 })
    }

    const { count: unreadCount } = await adminClient
      .from('notifications')
      .select('id', { count: 'exact', head: true })
      .eq('user_id', userId)
      .eq('is_read', false)

    const validUnreadCount = typeof unreadCount === 'number' && unreadCount > 0
      ? unreadCount
      : undefined

    const webSubs = rows.filter((sub) => (sub.platform ?? 'web') === 'web')
    const fcmSubs = rows.filter((sub) => sub.platform === 'fcm' && sub.fcm_token)

    let sentCount = 0
    const expiredIds: number[] = []

    if (webSubs.length > 0 && hasWebPushConfig && vapidPublicKey && vapidPrivateKey) {
      webpush.setVapidDetails(vapidSubject, vapidPublicKey, vapidPrivateKey)
      const notificationPayload = JSON.stringify({
        title,
        body,
        tag,
        url,
        unreadCount: validUnreadCount,
      })

      await Promise.all(
        webSubs.map(async (sub) => {
          if (!sub.p256dh || !sub.auth) return
          try {
            await webpush.sendNotification(
              {
                endpoint: sub.endpoint,
                keys: {
                  p256dh: sub.p256dh,
                  auth: sub.auth,
                },
              },
              notificationPayload,
            )
            sentCount += 1
          } catch (err) {
            const statusCode = typeof err === 'object' && err !== null && 'statusCode' in err
              ? Number((err as { statusCode?: unknown }).statusCode)
              : 0
            if (statusCode === 404 || statusCode === 410) {
              expiredIds.push(Number(sub.id))
            } else {
              console.error('Gagal mengirim Web Push ke perangkat:', statusCode, err)
            }
          }
        }),
      )
    }

    if (fcmSubs.length > 0 && fcmAccount) {
      const accessToken = await getFcmAccessToken(fcmAccount)
      const fcmUrl = `https://fcm.googleapis.com/v1/projects/${fcmAccount.project_id}/messages:send`

      await Promise.all(
        fcmSubs.map(async (sub) => {
          if (!sub.fcm_token) return
          try {
            const fcmResponse = await fetch(fcmUrl, {
              method: 'POST',
              headers: {
                Authorization: `Bearer ${accessToken}`,
                'Content-Type': 'application/json',
              },
              body: JSON.stringify({
                message: {
                  token: sub.fcm_token,
                  notification: { title, body },
                  data: {
                    tag,
                    url,
                    unreadCount: validUnreadCount ? String(validUnreadCount) : '0',
                  },
                  android: {
                    priority: 'HIGH',
                    notification: {
                      channel_id: 'kaskita_default',
                      tag,
                      notification_count: validUnreadCount,
                    },
                  },
                },
              }),
            })
            if (fcmResponse.ok) {
              sentCount += 1
            } else {
              const errText = await fcmResponse.text()
              if (isFcmUnregisteredError(fcmResponse.status, errText)) {
                expiredIds.push(Number(sub.id))
              } else {
                console.error('Gagal mengirim FCM ke perangkat:', fcmResponse.status, errText)
              }
            }
          } catch (err) {
            console.error('Exception saat mengirim FCM ke perangkat:', err)
          }
        }),
      )
    }

    if (expiredIds.length > 0) {
      await adminClient.from('push_subscriptions').delete().in('id', expiredIds)
    }

    return jsonResponse({ sent: sentCount, removed: expiredIds.length })
  } catch (error) {
    console.error('send-push-notification gagal:', error)
    return jsonResponse({ message: 'Pengiriman push notification gagal.' }, 500)
  }
})
