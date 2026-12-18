import { useMemo, useRef, useState, type FormEvent } from 'react'
import {
  ArrowRight,
  Calendar,
  Clock3,
  MapPin,
  Megaphone,
  Pencil,
  Pin,
  Plus,
  Search,
  Trash2,
  X,
} from 'lucide-react'
import { useAuth } from '../../auth/AuthContext'
import { Button, Card, EmptyState, LoadingState, Notice, SectionTitle } from '../../components/UI'
import { useResource } from '../../hooks/useResource'
import { api, jsonBody } from '../../lib/api'
import { formatDate } from '../../lib/format'
import type { Announcement, AnnouncementCategory } from '../../types'

const EMPTY_ANNOUNCEMENTS: Announcement[] = []

const CATEGORY_OPTIONS: { value: AnnouncementCategory; label: string }[] = [
  { value: 'INFO', label: 'Info Umum' },
  { value: 'KEGIATAN', label: 'Kegiatan' },
  { value: 'PENTING', label: 'Penting' },
  { value: 'RAPAT', label: 'Rapat Warga' },
]

const CATEGORY_LABEL: Record<AnnouncementCategory, string> = {
  INFO: 'Info Umum',
  KEGIATAN: 'Kegiatan',
  PENTING: 'Penting',
  RAPAT: 'Rapat Warga',
}

function getJakartaToday(): string {
  const parts = new Intl.DateTimeFormat('en', {
    timeZone: 'Asia/Jakarta',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(new Date())
  const year = parts.find((part) => part.type === 'year')?.value ?? ''
  const month = parts.find((part) => part.type === 'month')?.value ?? ''
  const day = parts.find((part) => part.type === 'day')?.value ?? ''
  return `${year}-${month}-${day}`
}

function isAnnouncementVisibleNow(item: Announcement, today: string): boolean {
  if (!item.isActive) return false
  if (item.expiresAt && item.expiresAt < today) return false
  return true
}

function isAnnouncementExpired(item: Announcement, today: string): boolean {
  return Boolean(item.expiresAt && item.expiresAt < today)
}

function hasEventDetails(item: Announcement): boolean {
  return Boolean(item.eventDate || item.eventTime || item.eventLocation)
}

function AnnouncementEventMeta({
  item,
  compact = false,
}: {
  item: Announcement
  compact?: boolean
}) {
  if (!hasEventDetails(item)) return null

  return (
    <div className={`announcement-event-box${compact ? ' announcement-event-box-compact' : ''}`}>
      {item.eventDate && (
        <span className="announcement-event-chip">
          <Calendar size={12} aria-hidden="true" />
          <span>{formatDate(item.eventDate)}</span>
        </span>
      )}
      {item.eventTime && (
        <span className="announcement-event-chip">
          <Clock3 size={12} aria-hidden="true" />
          <span>{item.eventTime}</span>
        </span>
      )}
      {item.eventLocation && (
        <span className="announcement-event-chip">
          <MapPin size={12} aria-hidden="true" />
          <span>{item.eventLocation}</span>
        </span>
      )}
    </div>
  )
}

export function AnnouncementsHighlightCard({
  onOpenAll,
}: {
  onOpenAll: () => void
}) {
  const resource = useResource<Announcement[]>('/api/announcements')
  const today = useMemo(() => getJakartaToday(), [])
  const visibleItems = useMemo(
    () =>
      (resource.data ?? EMPTY_ANNOUNCEMENTS)
        .filter((item) => isAnnouncementVisibleNow(item, today))
        .slice(0, 3),
    [resource.data, today],
  )

  if (resource.error || (!resource.loading && visibleItems.length === 0)) {
    return null
  }

  return (
    <Card className="announcement-highlight-card">
      <SectionTitle
        title="Pengumuman Lingkungan"
        description="Informasi terbaru dari pengurus blok."
        action={
          <Button
            type="button"
            variant="ghost"
            className="button-small"
            onClick={onOpenAll}
          >
            Lihat semua <ArrowRight size={14} />
          </Button>
        }
      />
      {resource.loading && !resource.data ? (
        <LoadingState label="Memuat pengumuman..." />
      ) : (
        <div className="announcement-highlight-list">
          {visibleItems.map((item) => (
            <button
              key={item.id}
              type="button"
              className={`announcement-highlight-item${item.isPinned ? ' announcement-item-pinned' : ''}`}
              onClick={onOpenAll}
            >
              <div className="announcement-meta-row">
                <span className={`announcement-badge announcement-cat-${item.category.toLowerCase()}`}>
                  {CATEGORY_LABEL[item.category]}
                </span>
                {item.isPinned && (
                  <span className="announcement-pin-pill">
                    <Pin size={11} /> Disematkan
                  </span>
                )}
                <span className="announcement-date">{formatDate(item.createdAt)}</span>
              </div>
              <strong>{item.title}</strong>
              <AnnouncementEventMeta item={item} compact />
              <p>{item.content}</p>
            </button>
          ))}
        </div>
      )}
    </Card>
  )
}

export function AnnouncementsPanel() {
  const { user } = useAuth()
  const permission = user?.menus.find((menu) => menu.key === 'announcements')
  const canCreate = Boolean(permission?.canCreate)
  const canUpdate = Boolean(permission?.canUpdate)
  const canDelete = Boolean(permission?.canDelete)
  const canManage = canCreate || canUpdate || canDelete

  const resource = useResource<Announcement[]>('/api/announcements')
  const dialogRef = useRef<HTMLDialogElement>(null)
  const today = useMemo(() => getJakartaToday(), [])

  const [editing, setEditing] = useState<Announcement | null>(null)
  const [title, setTitle] = useState('')
  const [content, setContent] = useState('')
  const [category, setCategory] = useState<AnnouncementCategory>('INFO')
  const [isPinned, setIsPinned] = useState(false)
  const [isActive, setIsActive] = useState(true)
  const [expiresAt, setExpiresAt] = useState('')
  const [eventDate, setEventDate] = useState('')
  const [eventTime, setEventTime] = useState('')
  const [eventLocation, setEventLocation] = useState('')

  const [search, setSearch] = useState('')
  const [categoryFilter, setCategoryFilter] = useState<'ALL' | AnnouncementCategory>('ALL')
  const [statusFilter, setStatusFilter] = useState<'ACTIVE' | 'ALL'>(canManage ? 'ALL' : 'ACTIVE')
  const [formError, setFormError] = useState<string | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const [success, setSuccess] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [actingId, setActingId] = useState<number | null>(null)

  const announcements = resource.data ?? EMPTY_ANNOUNCEMENTS

  const filtered = useMemo(() => {
    const query = search.trim().toLocaleLowerCase('id')
    return announcements.filter((item) => {
      if (!canManage || statusFilter === 'ACTIVE') {
        if (!isAnnouncementVisibleNow(item, today)) return false
      }
      if (categoryFilter !== 'ALL' && item.category !== categoryFilter) {
        return false
      }
      if (!query) return true
      return `${item.title} ${item.content} ${item.authorName ?? ''}`
        .toLocaleLowerCase('id')
        .includes(query)
    })
  }, [announcements, canManage, categoryFilter, search, statusFilter, today])

  function openCreateDialog() {
    setEditing(null)
    setTitle('')
    setContent('')
    setCategory('INFO')
    setIsPinned(false)
    setIsActive(true)
    setExpiresAt('')
    setEventDate('')
    setEventTime('')
    setEventLocation('')
    setFormError(null)
    setSuccess(null)
    dialogRef.current?.showModal()
  }

  function openEditDialog(item: Announcement) {
    setEditing(item)
    setTitle(item.title)
    setContent(item.content)
    setCategory(item.category)
    setIsPinned(item.isPinned)
    setIsActive(item.isActive)
    setExpiresAt(item.expiresAt ?? '')
    setEventDate(item.eventDate ?? '')
    setEventTime(item.eventTime ?? '')
    setEventLocation(item.eventLocation ?? '')
    setFormError(null)
    setSuccess(null)
    dialogRef.current?.showModal()
  }

  function closeDialog() {
    if (busy) return
    setFormError(null)
    dialogRef.current?.close()
  }

  async function handleSave(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setBusy(true)
    setFormError(null)
    setActionError(null)
    setSuccess(null)

    const payload = {
      title: title.trim(),
      content: content.trim(),
      category,
      isPinned,
      isActive,
      expiresAt: expiresAt.trim() || null,
      eventDate: eventDate.trim() || null,
      eventTime: eventTime.trim() || null,
      eventLocation: eventLocation.trim() || null,
    }

    try {
      if (editing) {
        await api(`/api/announcements/${editing.id}`, {
          method: 'PUT',
          body: jsonBody(payload),
        })
        setSuccess(`Pengumuman "${payload.title}" berhasil diperbarui.`)
      } else {
        await api('/api/announcements', {
          method: 'POST',
          body: jsonBody(payload),
        })
        setSuccess(`Pengumuman "${payload.title}" berhasil diterbitkan.`)
      }
      dialogRef.current?.close()
      await resource.reload()
    } catch (reason) {
      setFormError(
        reason instanceof Error ? reason.message : 'Pengumuman gagal disimpan.',
      )
    } finally {
      setBusy(false)
    }
  }

  async function handleTogglePin(item: Announcement) {
    setActingId(item.id)
    setActionError(null)
    setSuccess(null)
    try {
      await api(`/api/announcements/${item.id}`, {
        method: 'PUT',
        body: jsonBody({
          title: item.title,
          content: item.content,
          category: item.category,
          isPinned: !item.isPinned,
          isActive: item.isActive,
          expiresAt: item.expiresAt,
          eventDate: item.eventDate,
          eventTime: item.eventTime,
          eventLocation: item.eventLocation,
        }),
      })
      setSuccess(
        !item.isPinned
          ? `Pengumuman "${item.title}" disematkan di paling atas.`
          : `Sematan pada "${item.title}" dilepas.`,
      )
      await resource.reload()
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : 'Gagal memperbarui status sematan.',
      )
    } finally {
      setActingId(null)
    }
  }

  async function handleDelete(item: Announcement) {
    if (!window.confirm(`Hapus pengumuman "${item.title}"?`)) return
    setActingId(item.id)
    setActionError(null)
    setSuccess(null)
    try {
      await api(`/api/announcements/${item.id}`, { method: 'DELETE' })
      setSuccess(`Pengumuman "${item.title}" berhasil dihapus.`)
      await resource.reload()
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : 'Pengumuman gagal dihapus.',
      )
    } finally {
      setActingId(null)
    }
  }

  return (
    <div className="workspace-stack">
      <Card>
        <SectionTitle
          title="Papan Pengumuman Lingkungan"
          description={
            canManage
              ? 'Terbitkan, sematkan, atau arsipkan informasi resmi untuk seluruh warga blok.'
              : 'Info kerja bakti, rapat warga, dan pemberitahuan penting dari pengurus blok.'
          }
          action={
            canCreate ? (
              <Button type="button" onClick={openCreateDialog}>
                <Plus size={16} /> Buat pengumuman
              </Button>
            ) : (
              <span className="tiny-count">{filtered.length} info</span>
            )
          }
        />

        {resource.error && <Notice>{resource.error}</Notice>}
        {actionError && <Notice>{actionError}</Notice>}
        {success && <Notice variant="success">{success}</Notice>}

        <div className="payment-filter-panel">
          <div className="payment-filter-heading">
            <strong>
              Daftar pengumuman ({filtered.length} dari {announcements.length})
            </strong>
            {(search || categoryFilter !== 'ALL' || (canManage && statusFilter !== 'ALL')) && (
              <button
                type="button"
                className="payment-filter-reset"
                onClick={() => {
                  setSearch('')
                  setCategoryFilter('ALL')
                  setStatusFilter(canManage ? 'ALL' : 'ACTIVE')
                }}
              >
                Reset filter
              </button>
            )}
          </div>
          <div className="payment-filter-controls">
            <label className="payment-filter-search">
              <Search size={14} aria-hidden="true" />
              <input
                value={search}
                onChange={(event) => setSearch(event.target.value)}
                placeholder="Cari judul atau isi pengumuman..."
                aria-label="Cari pengumuman"
              />
              {search && (
                <button
                  type="button"
                  onClick={() => setSearch('')}
                  aria-label="Hapus pencarian"
                >
                  <X size={13} />
                </button>
              )}
            </label>
            <select
              value={categoryFilter}
              onChange={(event) =>
                setCategoryFilter(event.target.value as 'ALL' | AnnouncementCategory)
              }
              aria-label="Filter kategori pengumuman"
            >
              <option value="ALL">Semua kategori</option>
              {CATEGORY_OPTIONS.map((option) => (
                <option key={option.value} value={option.value}>
                  {option.label}
                </option>
              ))}
            </select>
            {canManage && (
              <select
                value={statusFilter}
                onChange={(event) =>
                  setStatusFilter(event.target.value as 'ACTIVE' | 'ALL')
                }
                aria-label="Filter status pengumuman"
              >
                <option value="ALL">Semua status</option>
                <option value="ACTIVE">Hanya aktif</option>
              </select>
            )}
          </div>
        </div>

        {resource.loading && !resource.data ? (
          <LoadingState label="Memuat pengumuman..." />
        ) : filtered.length === 0 ? (
          <EmptyState
            title="Belum ada pengumuman"
            description={
              canCreate
                ? 'Klik "Buat pengumuman" untuk membagikan info terbaru kepada warga.'
                : 'Saat ini belum ada pengumuman aktif dari pengurus lingkungan.'
            }
          />
        ) : (
          <div className="announcement-list">
            {filtered.map((item) => {
              const expired = isAnnouncementExpired(item, today)
              const muted = !item.isActive || expired
              return (
                <article
                  key={item.id}
                  className={`announcement-card${item.isPinned ? ' announcement-item-pinned' : ''}${muted ? ' announcement-item-muted' : ''}`}
                >
                  <div className="announcement-card-top">
                    <div className="announcement-meta-row">
                      <span className={`announcement-badge announcement-cat-${item.category.toLowerCase()}`}>
                        {CATEGORY_LABEL[item.category]}
                      </span>
                      {item.isPinned && (
                        <span className="announcement-pin-pill">
                          <Pin size={11} /> Disematkan
                        </span>
                      )}
                      {!item.isActive && (
                        <span className="announcement-status-pill">Nonaktif</span>
                      )}
                      {item.isActive && expired && (
                        <span className="announcement-status-pill">Kedaluwarsa</span>
                      )}
                    </div>
                    {(canUpdate || canDelete) && (
                      <div className="announcement-card-actions">
                        {canUpdate && (
                          <>
                            <button
                              type="button"
                              className="announcement-icon-btn"
                              onClick={() => void handleTogglePin(item)}
                              disabled={actingId === item.id}
                              title={item.isPinned ? 'Lepas sematan' : 'Sematkan di atas'}
                              aria-label={item.isPinned ? 'Lepas sematan' : 'Sematkan di atas'}
                            >
                              <Pin size={14} />
                            </button>
                            <button
                              type="button"
                              className="announcement-icon-btn"
                              onClick={() => openEditDialog(item)}
                              disabled={actingId === item.id}
                              title="Edit pengumuman"
                              aria-label="Edit pengumuman"
                            >
                              <Pencil size={14} />
                            </button>
                          </>
                        )}
                        {canDelete && (
                          <button
                            type="button"
                            className="announcement-icon-btn announcement-icon-btn-danger"
                            onClick={() => void handleDelete(item)}
                            disabled={actingId === item.id}
                            title="Hapus pengumuman"
                            aria-label="Hapus pengumuman"
                          >
                            <Trash2 size={14} />
                          </button>
                        )}
                      </div>
                    )}
                  </div>

                  <h3 className="announcement-title">
                    <Megaphone size={16} aria-hidden="true" />
                    <span>{item.title}</span>
                  </h3>
                  <AnnouncementEventMeta item={item} />
                  <p className="announcement-body">{item.content}</p>

                  <div className="announcement-card-foot">
                    <span>
                      {item.authorName ? `Oleh ${item.authorName} · ` : ''}
                      {formatDate(item.createdAt)}
                    </span>
                    {item.expiresAt && (
                      <span className="announcement-expiry">
                        <Calendar size={12} aria-hidden="true" />
                        Berlaku s.d. {formatDate(item.expiresAt)}
                      </span>
                    )}
                  </div>
                </article>
              )
            })}
          </div>
        )}
      </Card>

      <dialog
        className="rbac-modal"
        ref={dialogRef}
        aria-labelledby="announcement-modal-title"
        onCancel={(event) => {
          event.preventDefault()
          closeDialog()
        }}
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="announcement-modal-title">
              {editing ? 'Edit pengumuman' : 'Buat pengumuman baru'}
            </h2>
            <p>Informasi aktif akan tampil di Ringkasan dan halaman Pengumuman warga.</p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup form pengumuman"
            onClick={closeDialog}
            disabled={busy}
          >
            <X size={18} />
          </button>
        </div>

        <form className="rbac-create-form" onSubmit={handleSave}>
          {formError && <Notice>{formError}</Notice>}
          <div className="rbac-create-grid">
            <label className="field field-wide">
              <span>Judul pengumuman</span>
              <input
                maxLength={120}
                value={title}
                onChange={(event) => setTitle(event.target.value)}
                placeholder="Contoh: Kerja Bakti Minggu Pagi"
                required
              />
            </label>
            <label className="field">
              <span>Kategori</span>
              <select
                value={category}
                onChange={(event) => setCategory(event.target.value as AnnouncementCategory)}
              >
                {CATEGORY_OPTIONS.map((option) => (
                  <option key={option.value} value={option.value}>
                    {option.label}
                  </option>
                ))}
              </select>
            </label>
            <label className="field">
              <span>Berlaku sampai <small>(opsional)</small></span>
              <input
                type="date"
                value={expiresAt}
                onChange={(event) => setExpiresAt(event.target.value)}
              />
            </label>
            <div className="field field-wide announcement-schedule-section">
              <span className="announcement-schedule-label">
                Waktu &amp; lokasi pelaksanaan <small>(opsional — kosongkan bila tidak ada jadwal khusus)</small>
              </span>
              <div className="announcement-schedule-grid">
                <label className="field">
                  <span>Tanggal pelaksanaan</span>
                  <input
                    type="date"
                    value={eventDate}
                    onChange={(event) => setEventDate(event.target.value)}
                  />
                </label>
                <label className="field">
                  <span>Jam / waktu</span>
                  <input
                    maxLength={60}
                    value={eventTime}
                    onChange={(event) => setEventTime(event.target.value)}
                    placeholder="Contoh: 08:00 - 11:00 WIB"
                  />
                </label>
                <label className="field field-wide">
                  <span>Tempat / lokasi</span>
                  <input
                    maxLength={120}
                    value={eventLocation}
                    onChange={(event) => setEventLocation(event.target.value)}
                    placeholder="Contoh: Pos Ronda Blok F / Lapangan RT"
                  />
                </label>
              </div>
            </div>
            <label className="field field-wide">
              <span>Isi pengumuman</span>
              <textarea
                rows={5}
                maxLength={2000}
                value={content}
                onChange={(event) => setContent(event.target.value)}
                placeholder="Tuliskan detail waktu, tempat, atau informasi penting untuk warga..."
                required
              />
            </label>
            <div className="field field-wide announcement-toggles">
              <label className="announcement-checkbox">
                <input
                  type="checkbox"
                  checked={isPinned}
                  onChange={(event) => setIsPinned(event.target.checked)}
                />
                <span>Sematkan di paling atas</span>
              </label>
              <label className="announcement-checkbox">
                <input
                  type="checkbox"
                  checked={isActive}
                  onChange={(event) => setIsActive(event.target.checked)}
                />
                <span>Tampilkan (Aktif)</span>
              </label>
            </div>
          </div>

          <div className="form-actions">
            <Button type="button" variant="ghost" onClick={closeDialog} disabled={busy}>
              Batal
            </Button>
            <Button type="submit" disabled={busy}>
              {busy
                ? 'Menyimpan...'
                : editing
                  ? 'Simpan perubahan'
                  : 'Terbitkan pengumuman'}
            </Button>
          </div>
        </form>
      </dialog>
    </div>
  )
}
