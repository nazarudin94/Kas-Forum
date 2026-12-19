import { Capacitor, type PluginListenerHandle } from '@capacitor/core'
import { PushNotifications } from '@capacitor/push-notifications'
import { api, jsonBody } from './api'

export type WebPushState =
  | 'unsupported'
  | 'not-configured'
  | 'denied'
  | 'enabled'
  | 'disabled'

const FCM_TOKEN_STORAGE_KEY = 'kaskita_fcm_token_v1'

function getVapidPublicKey(): string {
  return (import.meta.env.VITE_VAPID_PUBLIC_KEY ?? '').trim()
}

function isNativePushPlatform(): boolean {
  return Capacitor.isNativePlatform()
}

function getStoredFcmToken(): string | null {
  try {
    const token = window.localStorage.getItem(FCM_TOKEN_STORAGE_KEY)?.trim()
    return token || null
  } catch {
    return null
  }
}

function setStoredFcmToken(token: string | null): void {
  try {
    if (token) {
      window.localStorage.setItem(FCM_TOKEN_STORAGE_KEY, token)
    } else {
      window.localStorage.removeItem(FCM_TOKEN_STORAGE_KEY)
    }
  } catch {
    // Abaikan error storage
  }
}

export function isWebPushSupported(): boolean {
  if (typeof window === 'undefined') return false
  if (isNativePushPlatform()) return true
  return (
    'serviceWorker' in navigator &&
    'PushManager' in window &&
    'Notification' in window
  )
}

function urlBase64ToUint8Array(base64String: string): Uint8Array<ArrayBuffer> {
  const padding = '='.repeat((4 - (base64String.length % 4)) % 4)
  const base64 = (base64String + padding).replace(/-/g, '+').replace(/_/g, '/')
  const rawData = window.atob(base64)
  const buffer = new ArrayBuffer(rawData.length)
  const outputArray = new Uint8Array(buffer)
  for (let i = 0; i < rawData.length; i += 1) {
    outputArray[i] = rawData.charCodeAt(i)
  }
  return outputArray
}

async function getNativePushState(): Promise<WebPushState> {
  const perm = await PushNotifications.checkPermissions()
  if (perm.receive === 'denied') return 'denied'
  if (perm.receive === 'granted' && getStoredFcmToken()) return 'enabled'
  return 'disabled'
}

async function enableNativePush(): Promise<WebPushState> {
  let perm = await PushNotifications.checkPermissions()
  if (perm.receive !== 'granted') {
    perm = await PushNotifications.requestPermissions()
  }
  if (perm.receive === 'denied') return 'denied'
  if (perm.receive !== 'granted') return 'disabled'

  const token = await new Promise<string>((resolve, reject) => {
    const handles: PluginListenerHandle[] = []
    let settled = false

    const cleanup = () => {
      window.clearTimeout(timerId)
      for (const handle of handles) {
        void handle.remove()
      }
    }

    const timerId = window.setTimeout(() => {
      if (settled) return
      settled = true
      cleanup()
      reject(new Error('Waktu tunggu token FCM habis. Pastikan google-services.json sudah terpasang di APK.'))
    }, 15_000)

    void Promise.all([
      PushNotifications.addListener('registration', (result) => {
        if (settled) return
        settled = true
        cleanup()
        if (result.value) {
          resolve(result.value)
        } else {
          reject(new Error('Token FCM kosong dari perangkat.'))
        }
      }),
      PushNotifications.addListener('registrationError', (error) => {
        if (settled) return
        settled = true
        cleanup()
        reject(new Error(error.error || 'Pendaftaran FCM gagal di perangkat.'))
      }),
    ]).then((registeredHandles) => {
      handles.push(...registeredHandles)
      if (!settled) {
        void PushNotifications.register().catch((err: unknown) => {
          if (settled) return
          settled = true
          cleanup()
          reject(err instanceof Error ? err : new Error('Gagal memanggil register() FCM.'))
        })
      }
    }).catch((err: unknown) => {
      if (settled) return
      settled = true
      cleanup()
      reject(err instanceof Error ? err : new Error('Gagal memasang listener FCM.'))
    })
  })

  await api('/api/push/subscribe', {
    method: 'POST',
    body: jsonBody({
      platform: 'fcm',
      fcmToken: token,
      userAgent: `capacitor-android/${navigator.userAgent}`.slice(0, 240),
    }),
  })
  setStoredFcmToken(token)
  return 'enabled'
}

async function disableNativePush(): Promise<WebPushState> {
  const token = getStoredFcmToken()
  try {
    if (token) {
      await api('/api/push/subscribe', {
        method: 'DELETE',
        body: jsonBody({ endpoint: `fcm:${token}` }),
      })
    }
  } finally {
    setStoredFcmToken(null)
    await PushNotifications.unregister().catch(() => undefined)
  }
  const perm = await PushNotifications.checkPermissions().catch(() => null)
  return perm?.receive === 'denied' ? 'denied' : 'disabled'
}

export async function getWebPushState(): Promise<WebPushState> {
  if (!isWebPushSupported()) return 'unsupported'
  if (isNativePushPlatform()) return getNativePushState()

  if (!getVapidPublicKey()) return 'not-configured'
  if (Notification.permission === 'denied') return 'denied'

  const registration = await navigator.serviceWorker.getRegistration('/sw.js')
  if (!registration) return 'disabled'
  const subscription = await registration.pushManager.getSubscription()
  return subscription ? 'enabled' : 'disabled'
}

export async function enableWebPush(): Promise<WebPushState> {
  if (!isWebPushSupported()) {
    throw new Error('Perangkat ini belum mendukung notifikasi push.')
  }
  if (isNativePushPlatform()) return enableNativePush()

  const vapidPublicKey = getVapidPublicKey()
  if (!vapidPublicKey) {
    throw new Error('Kunci publik Web Push belum dikonfigurasi (VITE_VAPID_PUBLIC_KEY).')
  }

  const permission = await Notification.requestPermission()
  if (permission === 'denied') return 'denied'
  if (permission !== 'granted') return 'disabled'

  const registration = await navigator.serviceWorker.register('/sw.js', { scope: '/' })
  await navigator.serviceWorker.ready

  let subscription = await registration.pushManager.getSubscription()
  if (!subscription) {
    subscription = await registration.pushManager.subscribe({
      userVisibleOnly: true,
      applicationServerKey: urlBase64ToUint8Array(vapidPublicKey),
    })
  }

  const json = subscription.toJSON()
  const p256dh = json.keys?.p256dh
  const auth = json.keys?.auth
  if (!subscription.endpoint || !p256dh || !auth) {
    throw new Error('Browser tidak mengembalikan data langganan notifikasi yang lengkap.')
  }

  await api('/api/push/subscribe', {
    method: 'POST',
    body: jsonBody({
      platform: 'web',
      endpoint: subscription.endpoint,
      p256dh,
      auth,
      userAgent: navigator.userAgent.slice(0, 240),
    }),
  })

  return 'enabled'
}

export async function disableWebPush(): Promise<WebPushState> {
  if (!isWebPushSupported()) return 'unsupported'
  if (isNativePushPlatform()) return disableNativePush()

  const registration = await navigator.serviceWorker.getRegistration('/sw.js')
  const subscription = await registration?.pushManager.getSubscription()
  if (subscription) {
    try {
      await api('/api/push/subscribe', {
        method: 'DELETE',
        body: jsonBody({ endpoint: subscription.endpoint }),
      })
    } finally {
      await subscription.unsubscribe()
    }
  }

  return Notification.permission === 'denied' ? 'denied' : 'disabled'
}

type BadgeNavigator = Navigator & {
  setAppBadge?: (count?: number) => Promise<void>
  clearAppBadge?: () => Promise<void>
}

export function syncAppBadge(unreadCount: number): void {
  if (typeof navigator === 'undefined') return
  const nav = navigator as BadgeNavigator
  if (unreadCount > 0 && typeof nav.setAppBadge === 'function') {
    void nav.setAppBadge(unreadCount).catch(() => undefined)
  } else if (typeof nav.clearAppBadge === 'function') {
    void nav.clearAppBadge().catch(() => undefined)
  }
}
