import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import webpush from 'npm:web-push@3.6.7'

type JsonRecord = Record<string, unknown>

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

  if (!supabaseUrl || !serviceRoleKey || !pushSecret || !vapidPublicKey || !vapidPrivateKey) {
    return jsonResponse({ message: 'Konfigurasi Web Push belum lengkap.' }, 500)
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

    webpush.setVapidDetails(vapidSubject, vapidPublicKey, vapidPrivateKey)

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema: 'public' },
    })

    const { data: subscriptions, error: queryError } = await adminClient
      .from('push_subscriptions')
      .select('id, endpoint, p256dh, auth')
      .eq('user_id', userId)
    if (queryError) throw queryError

    if (!subscriptions?.length) {
      return jsonResponse({ sent: 0, removed: 0 })
    }

    const { count: unreadCount } = await adminClient
      .from('notifications')
      .select('id', { count: 'exact', head: true })
      .eq('user_id', userId)
      .eq('is_read', false)

    const notificationPayload = JSON.stringify({
      title,
      body,
      tag,
      url,
      unreadCount: typeof unreadCount === 'number' && unreadCount > 0 ? unreadCount : undefined,
    })
    let sentCount = 0
    const expiredIds: number[] = []

    await Promise.all(
      subscriptions.map(async (sub) => {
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

    if (expiredIds.length > 0) {
      await adminClient.from('push_subscriptions').delete().in('id', expiredIds)
    }

    return jsonResponse({ sent: sentCount, removed: expiredIds.length })
  } catch (error) {
    console.error('send-push-notification gagal:', error)
    return jsonResponse({ message: 'Pengiriman push notification gagal.' }, 500)
  }
})
