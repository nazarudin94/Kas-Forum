self.addEventListener('push', (event) => {
  let payload = {
    title: 'KasKita',
    body: 'Ada pemberitahuan baru untuk Anda.',
    url: '/',
    tag: 'kaskita-notification',
  }

  if (event.data) {
    try {
      const parsed = event.data.json()
      if (parsed && typeof parsed === 'object') {
        payload = {
          title: typeof parsed.title === 'string' && parsed.title ? parsed.title : payload.title,
          body: typeof parsed.body === 'string' && parsed.body ? parsed.body : payload.body,
          url: typeof parsed.url === 'string' && parsed.url.startsWith('/') ? parsed.url : '/',
          tag: typeof parsed.tag === 'string' && parsed.tag ? parsed.tag : payload.tag,
          unreadCount: typeof parsed.unreadCount === 'number' && parsed.unreadCount > 0 ? parsed.unreadCount : undefined,
        }
      }
    } catch {
      const text = event.data.text()
      if (text) payload.body = text
    }
  }

  event.waitUntil(
    Promise.all([
      self.registration.showNotification(payload.title, {
        body: payload.body,
        icon: '/kaskita.svg',
        badge: '/kaskita.svg',
        tag: payload.tag,
        renotify: true,
        data: { url: payload.url },
      }),
      typeof self.navigator?.setAppBadge === 'function'
        ? self.navigator.setAppBadge(
          typeof payload.unreadCount === 'number' && payload.unreadCount > 0
            ? payload.unreadCount
            : undefined,
        ).catch(() => undefined)
        : Promise.resolve(),
    ]),
  )
})

self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  const rawUrl = event.notification.data && typeof event.notification.data.url === 'string'
    ? event.notification.data.url
    : '/'
  const targetUrl = new URL(rawUrl, self.location.origin).href

  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      for (const client of clients) {
        if (client.url.startsWith(self.location.origin) && 'focus' in client) {
          return client.focus()
        }
      }
      if (self.clients.openWindow) {
        return self.clients.openWindow(targetUrl)
      }
      return undefined
    }),
  )
})
