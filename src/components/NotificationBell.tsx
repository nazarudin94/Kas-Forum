import { useEffect, useRef, useState } from 'react'
import {
  Bell,
  BellOff,
  BellRing,
  CheckCheck,
  FileText,
  Info,
  Megaphone,
  Wallet,
} from 'lucide-react'
import { useResource } from '../hooks/useResource'
import { api } from '../lib/api'
import { formatDate } from '../lib/format'
import {
  disableWebPush,
  enableWebPush,
  getWebPushState,
  syncAppBadge,
  type WebPushState,
} from '../lib/push'
import type { AppNotification, NotificationCategory } from '../types'

const EMPTY_NOTIFICATIONS: AppNotification[] = []

function formatRelativeTime(value: string): string {
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return ''
  const diffSeconds = Math.floor((Date.now() - date.getTime()) / 1000)
  if (diffSeconds < 60) return 'Baru saja'
  const diffMinutes = Math.floor(diffSeconds / 60)
  if (diffMinutes < 60) return `${diffMinutes} mnt lalu`
  const diffHours = Math.floor(diffMinutes / 60)
  if (diffHours < 24) return `${diffHours} jam lalu`
  const diffDays = Math.floor(diffHours / 24)
  if (diffDays < 7) return `${diffDays} hari lalu`
  return formatDate(value)
}

function NotificationIcon({ category }: { category: NotificationCategory }) {
  if (category === 'PAYMENT') return <Wallet size={15} />
  if (category === 'ANNOUNCEMENT') return <Megaphone size={15} />
  if (category === 'DOCUMENT') return <FileText size={15} />
  return <Info size={15} />
}

export function NotificationBell({
  onNavigateTab,
}: {
  onNavigateTab: (tab: string) => void
}) {
  const resource = useResource<AppNotification[]>('/api/notifications')
  const reloadNotifications = resource.reload
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const [pushBusy, setPushBusy] = useState(false)
  const [pushState, setPushState] = useState<WebPushState>('unsupported')
  const [actionError, setActionError] = useState<string | null>(null)
  const containerRef = useRef<HTMLDivElement>(null)

  const notifications = resource.data ?? EMPTY_NOTIFICATIONS
  const unreadCount = notifications.filter((item) => !item.isRead).length

  useEffect(() => {
    if (!resource.data) return
    syncAppBadge(unreadCount)
  }, [resource.data, unreadCount])

  useEffect(() => {
    const refreshIfVisible = () => {
      if (document.visibilityState === 'visible') {
        void reloadNotifications()
      }
    }
    const intervalId = window.setInterval(refreshIfVisible, 45_000)
    window.addEventListener('focus', refreshIfVisible)
    return () => {
      window.clearInterval(intervalId)
      window.removeEventListener('focus', refreshIfVisible)
    }
  }, [reloadNotifications])

  useEffect(() => {
    if (!open) return

    const handleClickOutside = (event: MouseEvent) => {
      if (
        containerRef.current &&
        event.target instanceof Node &&
        !containerRef.current.contains(event.target)
      ) {
        setOpen(false)
      }
    }
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setOpen(false)
    }

    document.addEventListener('mousedown', handleClickOutside)
    document.addEventListener('keydown', handleKeyDown)
    return () => {
      document.removeEventListener('mousedown', handleClickOutside)
      document.removeEventListener('keydown', handleKeyDown)
    }
  }, [open])

  async function handleToggleOpen() {
    const nextOpen = !open
    setOpen(nextOpen)
    setActionError(null)
    if (nextOpen) {
      await Promise.all([
        reloadNotifications(),
        getWebPushState()
          .then((state) => setPushState(state))
          .catch(() => setPushState('unsupported')),
      ])
    }
  }

  async function handleEnablePush() {
    setPushBusy(true)
    setActionError(null)
    try {
      const nextState = await enableWebPush()
      setPushState(nextState)
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : 'Gagal mengaktifkan notifikasi HP.',
      )
    } finally {
      setPushBusy(false)
    }
  }

  async function handleDisablePush() {
    setPushBusy(true)
    setActionError(null)
    try {
      const nextState = await disableWebPush()
      setPushState(nextState)
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : 'Gagal mematikan notifikasi HP.',
      )
    } finally {
      setPushBusy(false)
    }
  }

  async function handleSelect(item: AppNotification) {
    setActionError(null)
    if (!item.isRead) {
      try {
        await api(`/api/notifications/${item.id}/read`, { method: 'POST' })
        await reloadNotifications()
      } catch (reason) {
        setActionError(
          reason instanceof Error ? reason.message : 'Gagal menandai notifikasi dibaca.',
        )
      }
    }
    if (item.targetTab) {
      onNavigateTab(item.targetTab)
      setOpen(false)
    }
  }

  async function handleMarkAllRead() {
    setBusy(true)
    setActionError(null)
    try {
      await api('/api/notifications/read-all', { method: 'POST' })
      await reloadNotifications()
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : 'Gagal menandai semua notifikasi dibaca.',
      )
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="notif-wrapper" ref={containerRef}>
      <button
        type="button"
        className={`notif-trigger${open ? ' notif-trigger-active' : ''}`}
        onClick={() => void handleToggleOpen()}
        aria-label={
          unreadCount > 0
            ? `Notifikasi (${unreadCount} belum dibaca)`
            : 'Notifikasi'
        }
        aria-expanded={open}
        aria-haspopup="true"
      >
        <Bell size={18} />
        {unreadCount > 0 && (
          <span className="notif-badge" aria-hidden="true">
            {unreadCount > 99 ? '99+' : unreadCount}
          </span>
        )}
      </button>

      {open && (
        <div className="notif-popover" role="region" aria-label="Daftar notifikasi">
          <div className="notif-popover-head">
            <strong>
              Notifikasi{unreadCount > 0 ? ` (${unreadCount})` : ''}
            </strong>
            {unreadCount > 0 && (
              <button
                type="button"
                className="notif-read-all-btn"
                onClick={() => void handleMarkAllRead()}
                disabled={busy}
              >
                <CheckCheck size={14} /> {busy ? 'Menyimpan...' : 'Tandai semua'}
              </button>
            )}
          </div>

          {pushState !== 'unsupported' && (
            <div className="notif-push-bar">
              {pushState === 'enabled' ? (
                <>
                  <span className="notif-push-status">
                    <BellRing size={13} /> Notif HP aktif
                  </span>
                  <button
                    type="button"
                    className="notif-push-btn notif-push-btn-off"
                    onClick={() => void handleDisablePush()}
                    disabled={pushBusy}
                  >
                    <BellOff size={12} /> {pushBusy ? 'Memproses...' : 'Matikan'}
                  </button>
                </>
              ) : pushState === 'disabled' ? (
                <>
                  <span className="notif-push-note">
                    Terima notif di layar kunci HP
                  </span>
                  <button
                    type="button"
                    className="notif-push-btn"
                    onClick={() => void handleEnablePush()}
                    disabled={pushBusy}
                  >
                    <BellRing size={12} /> {pushBusy ? 'Mengaktifkan...' : 'Aktifkan notif HP'}
                  </button>
                </>
              ) : pushState === 'denied' ? (
                <p className="notif-push-note">
                  Izin notifikasi browser diblokir. Aktifkan di pengaturan situs.
                </p>
              ) : (
                <p className="notif-push-note">
                  Push belum dikonfigurasi (VITE_VAPID_PUBLIC_KEY).
                </p>
              )}
            </div>
          )}

          {actionError && <p className="notif-error">{actionError}</p>}

          {resource.error ? (
            <p className="notif-empty">
              Notifikasi belum tersedia. Pastikan migrasi database terbaru sudah diterapkan.
            </p>
          ) : notifications.length === 0 ? (
            <p className="notif-empty">Belum ada notifikasi baru untuk Anda.</p>
          ) : (
            <div className="notif-list">
              {notifications.map((item) => (
                <button
                  key={item.id}
                  type="button"
                  className={`notif-item${!item.isRead ? ' notif-item-unread' : ''}`}
                  onClick={() => void handleSelect(item)}
                >
                  <span className={`notif-icon notif-icon-${item.category.toLowerCase()}`}>
                    <NotificationIcon category={item.category} />
                  </span>
                  <span className="notif-content">
                    <span className="notif-title-row">
                      <strong>{item.title}</strong>
                      {!item.isRead && <span className="notif-dot" aria-label="Belum dibaca" />}
                    </span>
                    <span className="notif-body">{item.body}</span>
                    <small className="notif-time">{formatRelativeTime(item.createdAt)}</small>
                  </span>
                </button>
              ))}
            </div>
          )}
        </div>
      )}
    </div>
  )
}
