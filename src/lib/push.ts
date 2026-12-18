import { Capacitor } from '@capacitor/core'
import { api, jsonBody } from './api'

export type WebPushState =
  | 'unsupported'
  | 'not-configured'
  | 'denied'
  | 'enabled'
  | 'disabled'

function getVapidPublicKey(): string {
  return (import.meta.env.VITE_VAPID_PUBLIC_KEY ?? '').trim()
}

export function isWebPushSupported(): boolean {
  return (
    typeof window !== 'undefined' &&
    !Capacitor.isNativePlatform() &&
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

export async function getWebPushState(): Promise<WebPushState> {
  if (!isWebPushSupported()) return 'unsupported'
  if (!getVapidPublicKey()) return 'not-configured'
  if (Notification.permission === 'denied') return 'denied'

  const registration = await navigator.serviceWorker.getRegistration('/sw.js')
  if (!registration) return 'disabled'
  const subscription = await registration.pushManager.getSubscription()
  return subscription ? 'enabled' : 'disabled'
}

export async function enableWebPush(): Promise<WebPushState> {
  if (!isWebPushSupported()) {
    throw new Error('Browser ini belum mendukung notifikasi push.')
  }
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
