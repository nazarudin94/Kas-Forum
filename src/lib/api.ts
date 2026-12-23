import { getSupabase } from './supabase'
import type { MoneyValue, PaymentBillOption } from '../types'

type Row = Record<string, unknown>

function rel(row: Row, key: string): Row | null {
  const value = row[key]
  const entry = Array.isArray(value) ? value[0] : value
  return typeof entry === 'object' && entry !== null ? (entry as Row) : null
}

function str(value: unknown, fallback = ''): string {
  return typeof value === 'string' ? value : fallback
}

function optStr(value: unknown): string | null {
  return typeof value === 'string' ? value : null
}

function num(value: unknown): number {
  return Number(value)
}

function optNum(value: unknown): number | null {
  return value === null || value === undefined ? null : Number(value)
}

function money(value: unknown): MoneyValue {
  if (typeof value === 'number' || typeof value === 'string') return value
  return 0
}

function toError(error: { message?: string } | Error): Error {
  if (error instanceof Error) return error
  return new Error(typeof error.message === 'string' && error.message ? error.message : 'Permintaan ke Supabase gagal.')
}

function unwrap<T>(result: { data: T; error: { message?: string } | Error | null }): T {
  if (result.error) throw toError(result.error)
  return result.data
}

function unwrapRows<T>(result: { data: T[] | null; error: { message?: string } | Error | null }): T[] {
  if (result.error) throw toError(result.error)
  if (!result.data) throw new Error('Supabase tidak mengembalikan daftar data.')
  return result.data
}

async function extractEdgeFunctionError(error: { message?: string; context?: unknown }, fallback: string): Promise<string> {
  let message = error.message || fallback
  if ('context' in error && error.context instanceof Response) {
    try {
      const errorPayload: unknown = await error.context.clone().json()
      if (
        typeof errorPayload === 'object'
        && errorPayload !== null
        && 'message' in errorPayload
        && typeof errorPayload.message === 'string'
      ) {
        message = errorPayload.message
      }
    } catch {
      message = error.message || fallback
    }
  }
  return message || fallback
}

function bodyOf(options: RequestInit): Record<string, unknown> {
  if (typeof options.body !== 'string') return {}
  const parsed: unknown = JSON.parse(options.body)
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    throw new Error('Format data permintaan tidak valid.')
  }
  return parsed as Record<string, unknown>
}

function pengurusPayload(body: Record<string, unknown>) {
  const requiredText = (key: string, label: string, maxLength: number) => {
    const value = typeof body[key] === 'string' ? body[key].trim() : ''
    if (!value) throw new Error(`${label} wajib diisi.`)
    if (value.length > maxLength) throw new Error(`${label} maksimal ${maxLength} karakter.`)
    return value
  }

  const phone = requiredText('phone', 'Nomor HP', 30)
  if (!/^[0-9+() -]{6,30}$/.test(phone)) {
    throw new Error('Nomor HP hanya boleh berisi angka, spasi, +, tanda kurung, atau tanda hubung.')
  }

  return {
    position: requiredText('position', 'Jabatan', 80),
    full_name: requiredText('fullName', 'Nama', 120),
    block_code: requiredText('blockCode', 'Blok', 20),
    house_number: requiredText('houseNumber', 'Nomor rumah', 30),
    phone,
  }
}

function announcementPayload(body: Record<string, unknown>) {
  const title = typeof body.title === 'string' ? body.title.trim() : ''
  if (!title) throw new Error('Judul pengumuman wajib diisi.')
  if (title.length > 120) throw new Error('Judul pengumuman maksimal 120 karakter.')

  const content = typeof body.content === 'string' ? body.content.trim() : ''
  if (!content) throw new Error('Isi pengumuman wajib diisi.')
  if (content.length > 2000) throw new Error('Isi pengumuman maksimal 2000 karakter.')

  const rawCategory = typeof body.category === 'string' ? body.category : 'INFO'
  const category = ['INFO', 'KEGIATAN', 'PENTING', 'RAPAT'].includes(rawCategory)
    ? rawCategory
    : 'INFO'

  const rawExpiresAt = typeof body.expiresAt === 'string' ? body.expiresAt.trim() : ''
  if (rawExpiresAt && !/^\d{4}-\d{2}-\d{2}$/.test(rawExpiresAt)) {
    throw new Error('Format tanggal berakhir tidak valid.')
  }

  const rawEventDate = typeof body.eventDate === 'string' ? body.eventDate.trim() : ''
  if (rawEventDate && !/^\d{4}-\d{2}-\d{2}$/.test(rawEventDate)) {
    throw new Error('Format tanggal pelaksanaan tidak valid.')
  }

  const eventTime = typeof body.eventTime === 'string' ? body.eventTime.trim() : ''
  if (eventTime.length > 60) {
    throw new Error('Waktu pelaksanaan maksimal 60 karakter.')
  }

  const eventLocation = typeof body.eventLocation === 'string' ? body.eventLocation.trim() : ''
  if (eventLocation.length > 120) {
    throw new Error('Lokasi pelaksanaan maksimal 120 karakter.')
  }

  return {
    title,
    content,
    category,
    is_pinned: Boolean(body.isPinned),
    is_active: body.isActive === undefined ? true : Boolean(body.isActive),
    expires_at: rawExpiresAt || null,
    event_date: rawEventDate || null,
    event_time: eventTime || null,
    event_location: eventLocation || null,
  }
}

function mapAnnouncement(row: Row) {
  return {
    id: num(row.id),
    title: str(row.title),
    content: str(row.content),
    category: (optStr(row.category) ?? 'INFO') as 'INFO' | 'KEGIATAN' | 'PENTING' | 'RAPAT',
    isPinned: Boolean(row.is_pinned),
    isActive: Boolean(row.is_active),
    expiresAt: optStr(row.expires_at),
    eventDate: optStr(row.event_date),
    eventTime: optStr(row.event_time),
    eventLocation: optStr(row.event_location),
    authorName: optStr(row.author_name),
    createdAt: str(row.created_at),
    updatedAt: str(row.updated_at),
  }
}

function mapNotification(row: Row) {
  return {
    id: num(row.id),
    title: str(row.title),
    body: str(row.body),
    category: (optStr(row.category) ?? 'INFO') as 'PAYMENT' | 'ANNOUNCEMENT' | 'DOCUMENT' | 'SYSTEM' | 'INFO',
    targetTab: optStr(row.target_tab),
    isRead: Boolean(row.is_read),
    readAt: optStr(row.read_at),
    createdAt: str(row.created_at),
  }
}

function currentJakartaPeriod(): string {
  const parts = new Intl.DateTimeFormat('en', {
    timeZone: 'Asia/Jakarta',
    year: 'numeric',
    month: '2-digit',
  }).formatToParts(new Date())
  const year = parts.find((part) => part.type === 'year')?.value
  const month = parts.find((part) => part.type === 'month')?.value

  if (!year || !month) throw new Error('Periode bulan berjalan tidak dapat ditentukan.')
  return `${year}-${month}`
}

function offsetPeriod(period: string, offset: number): string {
  const [year, month] = period.split('-').map(Number)
  const date = new Date(Date.UTC(year, month - 1 + offset, 1))
  return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}`
}

function jakartaPeriodForDate(value: string): string {
  const parts = new Intl.DateTimeFormat('en', {
    timeZone: 'Asia/Jakarta',
    year: 'numeric',
    month: '2-digit',
  }).formatToParts(new Date(value))
  const year = parts.find((part) => part.type === 'year')?.value
  const month = parts.find((part) => part.type === 'month')?.value
  if (!year || !month) throw new Error('Periode tagihan tidak dapat ditentukan.')
  return `${year}-${month}`
}

function mapExpense(row: Row) {
  const fundRel = rel(row, 'finance_funds')
  return {
    id: num(row.id),
    fundId: num(row.fund_id),
    fundName: optStr(row.fund_name) ?? optStr(fundRel?.name) ?? '',
    title: str(row.title),
    description: optStr(row.description),
    amount: money(row.amount),
    expenseDate: str(row.expense_date),
    proofUrl: optStr(row.proof_url),
    status: str(row.status),
    voidReason: optStr(row.void_reason),
    voidedAt: optStr(row.voided_at),
    createdAt: str(row.created_at),
  }
}

function mapFund(row: Row) {
  return {
    id: num(row.id),
    name: str(row.name),
    type: str(row.type),
    amountPerHouse: money(row.amount_per_house),
    description: optStr(row.description),
    startDate: optStr(row.start_date),
    endDate: optStr(row.end_date),
    dueDay: optNum(row.due_day),
    status: str(row.status),
    createdAt: str(row.created_at),
  }
}

function mapPengurusMember(row: Row) {
  return {
    id: num(row.id),
    position: str(row.position),
    fullName: str(row.full_name),
    blockCode: str(row.block_code),
    houseNumber: str(row.house_number),
    phone: str(row.phone),
    createdAt: str(row.created_at),
    updatedAt: str(row.updated_at),
  }
}

function mapPayment(row: Row) {
  const housesRel = rel(row, 'houses')
  const billsRel = rel(row, 'bills')
  const fundsRel = rel(row, 'finance_funds')
  const usersRel = rel(row, 'users')
  return {
    id: num(row.id),
    billId: optNum(row.bill_id),
    houseId: optNum(row.house_id),
    houseCode: optStr(housesRel?.house_code) ?? optStr(row.house_code),
    blockCode: optStr(housesRel?.block_code) ?? optStr(row.block_code),
    periodKey: optStr(billsRel?.period_key) ?? optStr(row.period_key),
    fundId: num(row.fund_id),
    fundName: optStr(fundsRel?.name) ?? optStr(row.fund_name) ?? '',
    incomeSource: optStr(row.income_source) ?? undefined,
    amountPaid: money(row.amount_paid),
    paymentMethod: str(row.payment_method),
    proofUrl: optStr(row.proof_url),
    notes: optStr(row.notes),
    status: str(row.status),
    rejectReason: optStr(row.reject_reason),
    voidReason: optStr(row.void_reason),
    voidedAt: optStr(row.voided_at),
    createdAt: optStr(row.created_at) ?? undefined,
    submittedBy: optStr(usersRel?.full_name) ?? undefined,
    verifiedAt: optStr(row.verified_at),
    verifierName: optStr(row.verifier_name) ?? optStr(usersRel?.full_name),
    treasuryReceivedAt: optStr(row.treasury_received_at),
  }
}

function mapBill(row: Row) {
  const fundsRel = rel(row, 'finance_funds')
  return {
    id: num(row.id),
    fundId: num(row.fund_id),
    fundName: optStr(fundsRel?.name) ?? optStr(row.fund_name) ?? '',
    fundType: (optStr(fundsRel?.type) ?? optStr(row.fund_type) ?? 'RECURRING') as 'RECURRING' | 'EVENT',
    periodKey: str(row.period_key),
    amountDue: money(row.amount_due),
    status: str(row.status),
    dueDate: optStr(row.due_date),
    paidAt: optStr(row.paid_at),
    createdAt: str(row.created_at),
  }
}

export async function api<T>(path: string, options: RequestInit = {}): Promise<T> {
  const supabase = getSupabase()
  const method = (options.method ?? 'GET').toUpperCase()
  const body = bodyOf(options)

  if (path === '/api/public/summary' && method === 'GET') {
    const summary = unwrap(await supabase.rpc('get_public_finance_summary'))
    if (
      typeof summary !== 'object'
      || summary === null
      || !('totalCash' in summary)
      || !('totalTransfer' in summary)
    ) {
      throw new Error(
        'Ringkasan Supabase belum memuat total cash dan transfer. Terapkan migrasi 20261207000100_add_payment_method_totals_to_summary.sql.',
      )
    }
    return summary as T
  }

  if (path === '/api/pengurus/header' && method === 'GET') {
    const row = unwrap(await supabase
      .from('pengurus_header_settings')
      .select('eyebrow_text, title_text, subtitle_text, updated_at')
      .eq('id', 1)
      .maybeSingle()) as Row | null
    if (!row) return null as T
    return {
      eyebrowText: str(row.eyebrow_text),
      titleText: str(row.title_text),
      subtitleText: str(row.subtitle_text),
      updatedAt: optStr(row.updated_at),
    } as T
  }

  if ((path === '/api/pengurus/header' && (method === 'PUT' || method === 'POST'))) {
    const eyebrowText = typeof body.eyebrowText === 'string' ? body.eyebrowText.trim() : ''
    const titleText = typeof body.titleText === 'string' ? body.titleText.trim() : ''
    const subtitleText = typeof body.subtitleText === 'string' ? body.subtitleText.trim() : ''
    if (!eyebrowText || !titleText) {
      throw new Error('Label atas dan judul utama pengurus wajib diisi.')
    }

    const result = unwrap(await supabase
      .from('pengurus_header_settings')
      .upsert(
        {
          id: 1,
          eyebrow_text: eyebrowText,
          title_text: titleText,
          subtitle_text: subtitleText,
          updated_at: new Date().toISOString(),
        },
        { onConflict: 'id' },
      )
      .select('eyebrow_text, title_text, subtitle_text, updated_at')
      .single()) as Row
    return {
      eyebrowText: str(result.eyebrow_text),
      titleText: str(result.title_text),
      subtitleText: str(result.subtitle_text),
      updatedAt: optStr(result.updated_at),
    } as T
  }

  if (path === '/api/pengurus/header' && method === 'DELETE') {
    unwrap(await supabase
      .from('pengurus_header_settings')
      .delete()
      .eq('id', 1))
    return { message: 'Label header pengurus berhasil direset ke default.' } as T
  }

  if (path === '/api/pengurus/members' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('pengurus_members')
      .select('id, position, full_name, block_code, house_number, phone, created_at, updated_at')
      .order('position')
      .order('full_name'))
    return rows.map((row) => mapPengurusMember(row as Row)) as T
  }

  if (path === '/api/pengurus/members' && method === 'POST') {
    const result = unwrap(await supabase
      .from('pengurus_members')
      .insert(pengurusPayload(body))
      .select('id')
      .single())
    if (!result) throw new Error('Supabase tidak mengembalikan data pengurus yang dibuat.')
    return { id: Number(result.id), message: 'Data pengurus berhasil ditambahkan.' } as T
  }

  const pengurusMatch = path.match(/^\/api\/pengurus\/members\/(\d+)$/)
  if (pengurusMatch && method === 'PUT') {
    const result = unwrap(await supabase
      .from('pengurus_members')
      .update({ ...pengurusPayload(body), updated_at: new Date().toISOString() })
      .eq('id', Number(pengurusMatch[1]))
      .select('id')
      .single())
    if (!result) throw new Error('Supabase tidak mengembalikan data pengurus yang diperbarui.')
    return { id: Number(result.id), message: 'Data pengurus berhasil diperbarui.' } as T
  }

  if (pengurusMatch && method === 'DELETE') {
    const result = unwrap(await supabase
      .from('pengurus_members')
      .delete()
      .eq('id', Number(pengurusMatch[1]))
      .select('id')
      .single())
    if (!result) throw new Error('Data pengurus tidak ditemukan untuk dihapus.')
    return { message: 'Data pengurus berhasil dihapus.' } as T
  }

  if (path === '/api/announcements' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('announcements')
      .select('id, title, content, category, is_pinned, is_active, expires_at, event_date, event_time, event_location, author_name, created_at, updated_at')
      .order('is_pinned', { ascending: false })
      .order('created_at', { ascending: false }))
    return rows.map((row) => mapAnnouncement(row as Row)) as T
  }

  if (path === '/api/announcements' && method === 'POST') {
    const result = unwrap(await supabase
      .from('announcements')
      .insert(announcementPayload(body))
      .select('id')
      .single())
    if (!result) throw new Error('Supabase tidak mengembalikan pengumuman yang dibuat.')
    return { id: Number(result.id), message: 'Pengumuman berhasil diterbitkan.' } as T
  }

  const announcementMatch = path.match(/^\/api\/announcements\/(\d+)$/)
  if (announcementMatch && method === 'PUT') {
    const result = unwrap(await supabase
      .from('announcements')
      .update({ ...announcementPayload(body), updated_at: new Date().toISOString() })
      .eq('id', Number(announcementMatch[1]))
      .select('id')
      .single())
    if (!result) throw new Error('Supabase tidak mengembalikan pengumuman yang diperbarui.')
    return { id: Number(result.id), message: 'Pengumuman berhasil diperbarui.' } as T
  }

  if (announcementMatch && method === 'DELETE') {
    const result = unwrap(await supabase
      .from('announcements')
      .delete()
      .eq('id', Number(announcementMatch[1]))
      .select('id')
      .single())
    if (!result) throw new Error('Pengumuman tidak ditemukan untuk dihapus.')
    return { message: 'Pengumuman berhasil dihapus.' } as T
  }

  if (path === '/api/notifications' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('notifications')
      .select('id, title, body, category, target_tab, is_read, read_at, created_at')
      .order('created_at', { ascending: false })
      .limit(40))
    return rows.map((row) => mapNotification(row as Row)) as T
  }

  if (path === '/api/notifications/read-all' && method === 'POST') {
    const updatedCount = unwrap(await supabase.rpc('mark_all_notifications_read'))
    return { updatedCount: Number(updatedCount ?? 0) } as T
  }

  if (path === '/api/push/subscribe' && method === 'POST') {
    const { data: userData, error: userError } = await supabase.auth.getUser()
    if (userError) throw toError(userError)
    const userId = userData.user?.id
    if (!userId) throw new Error('Sesi pengguna tidak ditemukan.')

    const platform = body.platform === 'fcm' ? 'fcm' : 'web'
    const userAgent = typeof body.userAgent === 'string' ? body.userAgent.slice(0, 240) : null

    if (platform === 'fcm') {
      const fcmToken = typeof body.fcmToken === 'string' ? body.fcmToken.trim() : ''
      if (!fcmToken) throw new Error('Token FCM tidak ditemukan.')
      unwrap(await supabase
        .from('push_subscriptions')
        .upsert(
          {
            user_id: userId,
            platform: 'fcm',
            endpoint: `fcm:${fcmToken}`,
            fcm_token: fcmToken,
            p256dh: null,
            auth: null,
            user_agent: userAgent,
            updated_at: new Date().toISOString(),
          },
          { onConflict: 'endpoint' },
        ))
      return { message: 'Notifikasi HP berhasil diaktifkan.' } as T
    }

    const endpoint = typeof body.endpoint === 'string' ? body.endpoint.trim() : ''
    const p256dh = typeof body.p256dh === 'string' ? body.p256dh.trim() : ''
    const auth = typeof body.auth === 'string' ? body.auth.trim() : ''
    if (!endpoint || !p256dh || !auth) {
      throw new Error('Data langganan push tidak lengkap.')
    }

    unwrap(await supabase
      .from('push_subscriptions')
      .upsert(
        {
          user_id: userId,
          platform: 'web',
          endpoint,
          fcm_token: null,
          p256dh,
          auth,
          user_agent: userAgent,
          updated_at: new Date().toISOString(),
        },
        { onConflict: 'endpoint' },
      ))
    return { message: 'Notifikasi HP berhasil diaktifkan.' } as T
  }

  if (path === '/api/push/subscribe' && method === 'DELETE') {
    const endpoint = typeof body.endpoint === 'string' ? body.endpoint.trim() : ''
    if (!endpoint) throw new Error('Endpoint langganan push tidak ditemukan.')

    unwrap(await supabase
      .from('push_subscriptions')
      .delete()
      .eq('endpoint', endpoint))
    return { message: 'Notifikasi HP berhasil dimatikan.' } as T
  }

  const notificationReadMatch = path.match(/^\/api\/notifications\/(\d+)\/read$/)
  if (notificationReadMatch && method === 'POST') {
    unwrap(await supabase
      .from('notifications')
      .update({ is_read: true, read_at: new Date().toISOString() })
      .eq('id', Number(notificationReadMatch[1])))
    return { message: 'Notifikasi ditandai dibaca.' } as T
  }

  const tenantAccountsMatch = path.match(/^\/api\/sekretaris\/houses\/(\d+)\/tenants$/)
  if (tenantAccountsMatch && (method === 'GET' || method === 'POST')) {
    const { data, error } = await supabase.functions.invoke('tenant-user-management', {
      body: {
        ...(method === 'GET' ? { action: 'list' } : body),
        houseId: Number(tenantAccountsMatch[1]),
      },
    })
    if (error) {
      throw new Error(await extractEdgeFunctionError(error, 'Pengelolaan akun penyewa gagal.'))
    }
    if (method === 'GET') {
      const payload = (typeof data === 'object' && data !== null ? data : {}) as Row
      if (!Array.isArray(payload.tenants)) throw new Error('Supabase tidak mengembalikan daftar akun penyewa.')
      return payload.tenants.map((entry) => {
        const row = entry as Row
        return {
          id: str(row.id),
          username: str(row.username),
          fullName: str(row.full_name),
          isActive: Boolean(row.is_active),
          createdAt: str(row.created_at),
        }
      }) as T
    }
    return data as T
  }

  if (path === '/api/public/claimable-houses' && method === 'GET') {
    const rows = unwrapRows(await supabase.rpc('get_claimable_houses'))
    return rows.map((entry) => {
      const row = entry as Row
      return {
        houseId: num(row.house_id),
        houseCode: str(row.house_code),
        blockCode: str(row.block_code),
        houseNumber: str(row.house_number),
        hasAccount: Boolean(row.has_account),
      }
    }) as T
  }

  if (path === '/api/public/claim-house' && method === 'POST') {
    const { data, error } = await supabase.functions.invoke('claim-warga-account', {
      body,
    })
    if (error) {
      throw new Error(await extractEdgeFunctionError(error, 'Aktivasi akun warga gagal.'))
    }
    return data as T
  }

  if ((path === '/api/public/expenses' || path === '/api/ketua/expenses') && method === 'GET') {
    const result = await supabase.from('v_public_expenses').select('*').order('expense_date', { ascending: false })
    if (result.error) {
      // Fallback query tabel expenses jika view belum ada di PostgREST schema cache
      const fallback = await supabase
        .from('expenses')
        .select('id, fund_id, title, description, amount, expense_date, proof_url, status, created_at, finance_funds(name)')
        .eq('status', 'APPROVED')
        .order('expense_date', { ascending: false })
      if (!fallback.error && fallback.data) {
        return fallback.data.map((row) => mapExpense(row as Row)) as T
      }
    }
    const rows = unwrapRows(result)
    return rows.map((row) => mapExpense(row as Row)) as T
  }

  if (path === '/api/warga/bills' && method === 'GET') {
    // Jalankan sync idempoten di latar belakang
    try {
      await supabase.rpc('sync_resident_bills')
    } catch {
      // Abaikan jika sync belum tersedia, lanjutkan query tabel bills
    }

    const currentPeriod = currentJakartaPeriod()
    const { data: rows, error } = await supabase
      .from('bills')
      .select('id, fund_id, period_key, amount_due, status, due_date, paid_at, created_at, finance_funds!inner(name, type, status)')
      .eq('finance_funds.status', 'ACTIVE')
      .lte('period_key', currentPeriod)
      .order('period_key', { ascending: false })
      .order('due_date', { ascending: false, nullsFirst: false })
      .order('created_at', { ascending: false })

    if (error) throw toError(error)
    return (rows ?? [])
      .map((row) => mapBill(row as Row))
      .filter((bill) => bill.fundType === 'RECURRING' || bill.periodKey === currentPeriod) as T
  }

  if (path === '/api/payment-settings' && method === 'GET') {
    const { data, error } = await supabase
      .from('payment_settings')
      .select('max_prepayment_months, updated_at')
      .eq('id', 1)
      .maybeSingle()
    if (error || !data) {
      return { maxPrepaymentMonths: 12, updatedAt: null } as T
    }
    const row = data as Row
    const raw = Number(row.max_prepayment_months)
    const maxPrepaymentMonths = Number.isInteger(raw) && raw >= 0 && raw <= 24 ? raw : 12
    return {
      maxPrepaymentMonths,
      updatedAt: optStr(row.updated_at),
    } as T
  }

  if (path === '/api/bendahara/payment-settings' && (method === 'PUT' || method === 'POST')) {
    const raw = Number(body.maxPrepaymentMonths)
    if (!Number.isInteger(raw) || raw < 0 || raw > 24) {
      throw new Error('Batas bulan prabayar harus berupa bilangan bulat antara 0 sampai 24.')
    }
    const result = unwrap(await supabase
      .from('payment_settings')
      .upsert(
        {
          id: 1,
          max_prepayment_months: raw,
          updated_at: new Date().toISOString(),
        },
        { onConflict: 'id' },
      )
      .select('max_prepayment_months, updated_at')
      .single()) as Row
    return {
      maxPrepaymentMonths: Number(result.max_prepayment_months ?? raw),
      updatedAt: optStr(result.updated_at),
    } as T
  }

  if (path === '/api/warga/payment-options' && method === 'GET') {
    unwrap(await supabase.rpc('sync_resident_bills'))
    const currentPeriod = currentJakartaPeriod()
    const { data: settingsRow } = await supabase
      .from('payment_settings')
      .select('max_prepayment_months')
      .eq('id', 1)
      .maybeSingle()
    const rawLimit = settingsRow ? Number((settingsRow as Row).max_prepayment_months) : 12
    const maxPrepaymentMonths =
      Number.isInteger(rawLimit) && rawLimit >= 0 && rawLimit <= 24 ? rawLimit : 12
    const maxFuturePeriod = offsetPeriod(currentPeriod, maxPrepaymentMonths)
    const houseId = unwrap(await supabase.rpc('current_warga_house_id'))
    if (houseId === null || houseId === undefined) {
      throw new Error('Akun warga belum terhubung ke rumah.')
    }

    const [billRows, fundRows] = await Promise.all([
      supabase
        .from('bills')
        .select('id, fund_id, period_key, amount_due, status, due_date, paid_at, created_at, finance_funds!inner(name, type, status)')
        .eq('house_id', Number(houseId))
        .eq('finance_funds.status', 'ACTIVE')
        .lte('period_key', maxFuturePeriod)
        .order('period_key', { ascending: false }),
      supabase
        .from('finance_funds')
        .select('id, name, amount_per_house, start_date, end_date, created_at')
        .eq('status', 'ACTIVE')
        .eq('type', 'RECURRING')
        .gt('amount_per_house', 0),
    ])
    const bills = unwrapRows(billRows)
    const funds = unwrapRows(fundRows)
    const options: PaymentBillOption[] = []
    const existingFutureBills = new Set<string>()

    for (const row of bills) {
      const bill = mapBill(row as Row)
      const key = `${bill.fundId}:${bill.periodKey}`
      if (bill.periodKey > currentPeriod) {
        if (bill.fundType === 'RECURRING') existingFutureBills.add(key)
        if (
          bill.fundType === 'RECURRING' &&
          bill.status === 'UNPAID' &&
          bill.periodKey <= maxFuturePeriod
        ) {
          options.push({
            key: `future:${key}`,
            billId: null,
            fundId: bill.fundId,
            fundName: bill.fundName,
            fundType: bill.fundType,
            periodKey: bill.periodKey,
            amountDue: bill.amountDue,
            dueDate: bill.dueDate,
            isFuture: true,
          })
        }
        continue
      }

      if (
        bill.status === 'UNPAID' &&
        (bill.fundType === 'RECURRING' || bill.periodKey === currentPeriod)
      ) {
        options.push({
          key: `bill:${bill.id}`,
          billId: bill.id,
          fundId: bill.fundId,
          fundName: bill.fundName,
          fundType: bill.fundType,
          periodKey: bill.periodKey,
          amountDue: bill.amountDue,
          dueDate: bill.dueDate,
          isFuture: false,
        })
      }
    }

    for (const entry of funds) {
      const fund = entry as Row
      const fundId = num(fund.id)
      const startPeriod =
        typeof fund.start_date === 'string'
          ? fund.start_date.slice(0, 7)
          : jakartaPeriodForDate(String(fund.created_at))
      const endPeriod =
        typeof fund.end_date === 'string' ? fund.end_date.slice(0, 7) : null

      for (let offset = 1; offset <= maxPrepaymentMonths; offset += 1) {
        const periodKey = offsetPeriod(currentPeriod, offset)
        const key = `${fundId}:${periodKey}`
        if (
          periodKey < startPeriod ||
          periodKey > maxFuturePeriod ||
          (endPeriod !== null && periodKey > endPeriod) ||
          existingFutureBills.has(key)
        ) {
          continue
        }

        options.push({
          key: `future:${key}`,
          billId: null,
          fundId,
          fundName: str(fund.name),
          fundType: 'RECURRING',
          periodKey,
          amountDue: money(fund.amount_per_house),
          isFuture: true,
        })
      }
    }

    return options
      .filter((option) => !option.isFuture)
      .sort((left, right) => right.periodKey.localeCompare(left.periodKey))
      .concat(
        options
          .filter((option) => option.isFuture)
          .sort((left, right) => left.periodKey.localeCompare(right.periodKey)),
      ) as T
  }

  if (path === '/api/warga/profile' && method === 'GET') {
    return unwrap(await supabase.rpc('get_warga_profile')) as T
  }

  if (path === '/api/warga/profile' && method === 'PUT') {
    unwrap(await supabase.rpc('update_warga_profile', {
      requested_full_name: String(body.fullName ?? ''),
      requested_head_name: String(body.headName ?? ''),
      requested_occupancy_status: String(body.occupancyStatus ?? 'OWNER_OCCUPIED'),
      requested_phone: body.phone ? String(body.phone) : null,
      requested_owner_phone: body.ownerPhone ? String(body.ownerPhone) : null,
    }))
    return { message: 'Profil berhasil diperbarui.' } as T
  }

  if (path === '/api/warga/documents' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('resident_documents')
      .select('id, house_id, resident_type, resident_name, document_type, submission_method, object_path, status, review_note, uploaded_at, reviewed_at')
      .order('document_type'))
    return rows.map((entry) => {
      const row = entry as Row
      return {
        id: num(row.id),
        houseId: num(row.house_id),
        residentType: str(row.resident_type),
        residentName: str(row.resident_name),
        documentType: str(row.document_type),
        submissionMethod: str(row.submission_method),
        objectPath: optStr(row.object_path),
        status: str(row.status),
        reviewNote: optStr(row.review_note),
        uploadedAt: str(row.uploaded_at),
        reviewedAt: optStr(row.reviewed_at),
      }
    }) as T
  }

  if (path === '/api/warga/payments' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('payments')
      .select('id, bill_id, house_id, fund_id, amount_paid, payment_method, status, reject_reason, created_at, verified_at, finance_funds(name), bills(period_key)')
      .order('created_at', { ascending: false }))
    return rows.map((row) => mapPayment(row as Row)) as T
  }

  if (path === '/api/warga/payments' && method === 'POST') {
    unwrap(await supabase.rpc('submit_resident_payment_batch', {
      requested_bill_ids: Array.isArray(body.billIds)
        ? body.billIds.map((billId) => Number(billId))
        : [],
      requested_future_bills: Array.isArray(body.futureBills)
        ? body.futureBills
        : [],
      requested_proof_url: String(body.proofUrl ?? ''),
      requested_notes: String(body.notes ?? ''),
    }))
    return { message: 'Pengajuan pembayaran berhasil dikirim.' } as T
  }

  if (path === '/api/bendahara/payments/pending' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('payments')
      .select('id, bill_id, house_id, fund_id, income_source, amount_paid, payment_method, proof_url, notes, status, reject_reason, created_at, finance_funds(name), houses(house_code), users!payments_submitted_by_fkey(full_name)')
      .eq('status', 'PENDING')
      .order('created_at', { ascending: true }))
    return rows.map((row) => mapPayment(row as Row)) as T
  }

  if (path === '/api/bendahara/payments/awaiting-treasury' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('payments')
      .select('id, bill_id, house_id, fund_id, income_source, amount_paid, payment_method, status, verified_at, created_at, finance_funds(name), houses(house_code), users!payments_verified_by_fkey(full_name)')
      .eq('status', 'APPROVED')
      .is('treasury_received_at', null)
      .order('verified_at', { ascending: true }))
    return rows.map((row) => mapPayment(row as Row)) as T
  }

  if (path === '/api/bendahara/payments/approved-monthly' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('payments')
      .select('id, bill_id, house_id, fund_id, amount_paid, payment_method, proof_url, status, created_at, verified_at, treasury_received_at, finance_funds!inner(name, type), houses!inner(house_code, block_code), bills!inner(period_key), users!payments_verified_by_fkey(full_name)')
      .eq('status', 'APPROVED')
      .eq('finance_funds.type', 'RECURRING')
      .not('bill_id', 'is', null)
      .order('verified_at', { ascending: false, nullsFirst: false })
      .order('created_at', { ascending: false }))
    return rows.map((row) => mapPayment(row as Row)) as T
  }

  const reviewMatch = path.match(/^\/api\/bendahara\/payments\/(\d+)\/(approve|reject)$/)
  if (reviewMatch && method === 'POST') {
    unwrap(await supabase.rpc('review_payment', {
      requested_payment_id: Number(reviewMatch[1]),
      requested_action: reviewMatch[2],
      requested_reason: String(body.reason ?? ''),
    }))
    return { message: 'Status pembayaran berhasil diperbarui.' } as T
  }

  const treasuryReceiptMatch = path.match(/^\/api\/bendahara\/payments\/(\d+)\/receive$/)
  if (treasuryReceiptMatch && method === 'POST') {
    unwrap(await supabase.rpc('confirm_treasury_payment_receipt', {
      requested_payment_id: Number(treasuryReceiptMatch[1]),
    }))
    return { message: 'Penerimaan pembayaran oleh Bendahara utama berhasil dicatat.' } as T
  }

  if (path === '/api/bendahara/funds' && method === 'GET') {
    const rows = unwrapRows(await supabase.from('finance_funds').select('*').order('created_at', { ascending: false }))
    return rows.map((row) => mapFund(row as Row)) as T
  }

  if (path === '/api/bendahara/funds' && method === 'POST') {
    const id = unwrap(await supabase.rpc('create_fund', {
      requested_name: String(body.name),
      requested_type: String(body.type),
      requested_amount_per_house: Number(body.amountPerHouse),
      requested_description: String(body.description ?? ''),
      requested_start_date: body.startDate ? String(body.startDate) : null,
      requested_end_date: body.endDate ? String(body.endDate) : null,
      requested_due_day: body.dueDay !== undefined && body.dueDay !== null && String(body.dueDay) !== '' ? Number(body.dueDay) : 10,
      requested_status: String(body.status ?? 'ACTIVE'),
    }))
    return { id } as T
  }

  const fundMatch = path.match(/^\/api\/bendahara\/funds\/(\d+)$/)
  if (fundMatch && method === 'PUT') {
    unwrap(await supabase.rpc('update_fund', {
      requested_fund_id: Number(fundMatch[1]),
      requested_name: String(body.name),
      requested_type: String(body.type),
      requested_amount_per_house: Number(body.amountPerHouse),
      requested_description: String(body.description ?? ''),
      requested_start_date: body.startDate ? String(body.startDate) : null,
      requested_end_date: body.endDate ? String(body.endDate) : null,
      requested_due_day: body.dueDay !== undefined && body.dueDay !== null && String(body.dueDay) !== '' ? Number(body.dueDay) : 10,
      requested_status: String(body.status ?? 'ACTIVE'),
    }))
    return { message: 'Pos keuangan berhasil diperbarui.' } as T
  }

  if (fundMatch && method === 'DELETE') {
    unwrap(await supabase.rpc('delete_fund', {
      requested_fund_id: Number(fundMatch[1]),
    }))
    return { message: 'Pos keuangan berhasil dihapus.' } as T
  }

  if (path === '/api/bendahara/bills/generate' && method === 'POST') {
    const createdCount = unwrap(await supabase.rpc('generate_bills', {
      requested_fund_id: Number(body.fundId),
      requested_period_key: String(body.periodKey),
    }))
    return { createdCount } as T
  }

  const trendsMatch = path.match(/^\/api\/finance\/trends(?:\?months=(\d+))?$/)
  if (trendsMatch && method === 'GET') {
    const months = trendsMatch[1] ? Number(trendsMatch[1]) : 12
    return unwrap(await supabase.rpc('get_financial_trends', {
      requested_months: months,
    })) as T
  }

  if (path.startsWith('/api/finance/ledger') && method === 'GET') {
    const queryIndex = path.indexOf('?')
    const params = new URLSearchParams(queryIndex >= 0 ? path.slice(queryIndex + 1) : '')
    const startDate = params.get('startDate')?.trim() || null
    const endDate = params.get('endDate')?.trim() || null
    const rawFundId = params.get('fundId')?.trim() || ''
    const fundId = rawFundId && /^\d+$/.test(rawFundId) ? Number(rawFundId) : null
    return unwrap(await supabase.rpc('get_general_ledger', {
      requested_start_date: startDate,
      requested_end_date: endDate,
      requested_fund_id: fundId,
    })) as T
  }

  if (path === '/api/bendahara/expenses' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('expenses')
      .select('id, fund_id, title, description, amount, expense_date, proof_url, status, void_reason, voided_at, created_at, finance_funds(name)')
      .order('expense_date', { ascending: false }))
    return rows.map((row) => mapExpense(row as Row)) as T
  }

  if (path === '/api/bendahara/expenses' && method === 'POST') {
    const id = unwrap(await supabase.rpc('create_expense', {
      requested_fund_id: Number(body.fundId),
      requested_title: String(body.title),
      requested_amount: Number(body.amount),
      requested_date: String(body.expenseDate),
      requested_description: String(body.description ?? ''),
      requested_proof_url: String(body.proofUrl ?? ''),
    }))
    return { id, status: 'APPROVED' } as T
  }

  const expenseVoidMatch = path.match(/^\/api\/bendahara\/expenses\/(\d+)\/void$/)
  if (expenseVoidMatch && method === 'POST') {
    unwrap(await supabase.rpc('void_expense', {
      requested_expense_id: Number(expenseVoidMatch[1]),
      requested_reason: String(body.reason ?? ''),
    }))
    return { message: 'Pengeluaran berhasil dibatalkan.' } as T
  }

  const expenseItemMatch = path.match(/^\/api\/bendahara\/expenses\/(\d+)$/)
  if (expenseItemMatch && method === 'PUT') {
    unwrap(await supabase.rpc('update_expense', {
      requested_expense_id: Number(expenseItemMatch[1]),
      requested_fund_id: Number(body.fundId),
      requested_title: String(body.title ?? ''),
      requested_amount: Number(body.amount),
      requested_date: String(body.expenseDate ?? ''),
      requested_description: body.description ? String(body.description) : null,
      requested_proof_url: body.proofUrl === undefined ? null : String(body.proofUrl ?? ''),
      requested_reason: String(body.reason ?? ''),
    }))
    return { message: 'Pengeluaran berhasil diperbarui.' } as T
  }

  if (path === '/api/bendahara/income/other' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('payments')
      .select('id, bill_id, house_id, fund_id, income_source, amount_paid, payment_method, notes, status, void_reason, voided_at, created_at, verified_at, treasury_received_at, finance_funds(name), users!payments_verified_by_fkey(full_name)')
      .is('bill_id', null)
      .in('status', ['APPROVED', 'VOID'])
      .order('created_at', { ascending: false }))
    return rows.map((row) => mapPayment(row as Row)) as T
  }

  const otherIncomeItemMatch = path.match(/^\/api\/bendahara\/income\/other\/(\d+)$/)
  if (otherIncomeItemMatch && method === 'PUT') {
    unwrap(await supabase.rpc('update_other_income', {
      requested_payment_id: Number(otherIncomeItemMatch[1]),
      requested_fund_id: Number(body.fundId),
      requested_source: String(body.incomeSource ?? ''),
      requested_amount: Number(body.amountPaid),
      requested_method: String(body.paymentMethod ?? 'TRANSFER'),
      requested_notes: body.notes ? String(body.notes) : null,
      requested_reason: String(body.reason ?? ''),
    }))
    return { message: 'Pemasukan berhasil diperbarui.' } as T
  }

  const paymentVoidMatch = path.match(/^\/api\/bendahara\/payments\/(\d+)\/void$/)
  if (paymentVoidMatch && method === 'POST') {
    unwrap(await supabase.rpc('void_payment', {
      requested_payment_id: Number(paymentVoidMatch[1]),
      requested_reason: String(body.reason ?? ''),
    }))
    return { message: 'Pembayaran berhasil dibatalkan.' } as T
  }

  if (path === '/api/bendahara/income' && method === 'POST') {
    const id = unwrap(await supabase.rpc('record_other_income', {
      requested_fund_id: Number(body.fundId),
      requested_source: String(body.incomeSource),
      requested_amount: Number(body.amountPaid),
      requested_method: String(body.paymentMethod),
      requested_notes: String(body.notes ?? ''),
    }))
    return { id } as T
  }

  if (path === '/api/bendahara/bills/unpaid' && method === 'GET') {
    const rows = unwrapRows(await supabase.rpc('get_unpaid_bills_for_cash'))
    return rows.map((entry) => {
      const row = entry as Row
      const billId = optNum(row.bill_id)
      const houseId = num(row.house_id)
      const fundId = num(row.fund_id)
      const periodKey = str(row.period_key)
      return {
        key: billId !== null ? `bill:${billId}` : `future:${houseId}:${fundId}:${periodKey}`,
        billId,
        houseId,
        houseCode: str(row.house_code),
        headName: str(row.head_name),
        fundId,
        fundName: str(row.fund_name),
        fundType: (optStr(row.fund_type) ?? 'RECURRING') as 'RECURRING' | 'EVENT',
        periodKey,
        amountDue: money(row.amount_due),
        dueDate: optStr(row.due_date),
        isFuture: billId === null,
      }
    }) as T
  }

  if (path === '/api/bendahara/payments/cash' && method === 'POST') {
    unwrap(await supabase.rpc('record_cash_payment_batch', {
      requested_bill_ids: Array.isArray(body.billIds)
        ? body.billIds.map((billId) => Number(billId))
        : [],
      requested_amount: String(body.amountPaid ?? ''),
      requested_future_bills: Array.isArray(body.futureBills)
        ? body.futureBills
        : [],
      requested_house_id: body.houseId ? Number(body.houseId) : null,
    }))
    return { message: 'Pembayaran tunai berhasil dicatat.' } as T
  }

  const resetUserMatch = path.match(/^\/api\/(?:sekretaris|bendahara)\/users\/([^/]+)\/reset-password$/)
  const resetWargaMatch = path.match(/^\/api\/sekretaris\/warga\/(\d+)\/reset-password$/)
  if ((resetUserMatch || resetWargaMatch) && method === 'POST') {
    const resetBody = resetUserMatch
      ? { userId: resetUserMatch[1] }
      : { wargaId: Number(resetWargaMatch![1]) }
    const { data, error } = await supabase.functions.invoke('reset-warga-password', { body: resetBody })
    if (error) {
      throw new Error(await extractEdgeFunctionError(error, 'Password warga gagal direset.'))
    }
    if (!data) throw new Error('Supabase tidak mengembalikan hasil reset password.')
    return data as T
  }

  if (path === '/api/ketua/houses/arrears' && method === 'GET') {
    const [arrearsRes, wargaRes] = await Promise.all([
      supabase.from('v_house_arrears').select('*').order('house_code'),
      supabase.from('warga').select('id, house_id, ktp_verified, kk_verified'),
    ])
    const rows = unwrapRows(arrearsRes)
    const wargaById = new Map<number, { ktpVerified: boolean; kkVerified: boolean }>()
    const wargaByHouseId = new Map<number, { ktpVerified: boolean; kkVerified: boolean }>()
    if (wargaRes.data) {
      for (const w of wargaRes.data) {
        const wRow = w as Row
        const item = {
          ktpVerified: Boolean(wRow.ktp_verified),
          kkVerified: Boolean(wRow.kk_verified),
        }
        wargaById.set(num(wRow.id), item)
        if (wRow.house_id) {
          wargaByHouseId.set(num(wRow.house_id), item)
        }
      }
    }

    return rows.map((entry) => {
      const row = entry as Row
      const wById = row.warga_id ? wargaById.get(num(row.warga_id)) : null
      const wByHouse = row.house_id ? wargaByHouseId.get(num(row.house_id)) : null
      const ktpVerified = wById?.ktpVerified ?? wByHouse?.ktpVerified ?? Boolean(row.ktp_verified)
      const kkVerified = wById?.kkVerified ?? wByHouse?.kkVerified ?? Boolean(row.kk_verified)

      return {
        houseId: num(row.house_id),
        houseCode: str(row.house_code),
        blockCode: str(row.block_code),
        houseNumber: str(row.house_number),
        headName: str(row.head_name),
        occupancyStatus: (optStr(row.occupancy_status) ?? 'OWNER_OCCUPIED') as 'OWNER_OCCUPIED' | 'RENTED' | 'VACANT',
        ownerPhone: optStr(row.owner_phone),
        wargaId: optNum(row.warga_id),
        ktpVerified,
        kkVerified,
        isActive: Boolean(row.is_active),
        phoneMasked: optStr(row.phone_masked),
        phone: optStr(row.phone),
        claimCode: optStr(row.claim_code),
        hasAccount: Boolean(row.has_account),
        outstandingBillCount: Number(row.outstanding_bill_count ?? 0),
        outstandingAmount: money(row.outstanding_amount),
      }
    }) as T
  }

  if (path === '/api/sekretaris/houses' && method === 'POST') {
    unwrap(await supabase.rpc('save_house_record', {
      requested_house_id: body.houseId ? Number(body.houseId) : null,
      requested_block_code: String(body.blockCode ?? ''),
      requested_house_number: String(body.houseNumber ?? ''),
      requested_head_name: String(body.headName ?? ''),
      requested_occupancy_status: String(body.occupancyStatus ?? 'OWNER_OCCUPIED'),
      requested_owner_phone: body.ownerPhone ? String(body.ownerPhone) : null,
    }))
    return { message: 'Data rumah berhasil disimpan.' } as T
  }

  const houseActiveMatch = path.match(/^\/api\/sekretaris\/houses\/(\d+)\/active$/)
  if (houseActiveMatch && method === 'POST') {
    unwrap(await supabase.rpc('set_house_active', {
      requested_house_id: Number(houseActiveMatch[1]),
      requested_is_active: Boolean(body.isActive),
    }))
    return { message: 'Status rumah berhasil diperbarui.' } as T
  }

  const houseClaimCodeMatch = path.match(/^\/api\/sekretaris\/houses\/(\d+)\/claim-code$/)
  if (houseClaimCodeMatch && method === 'POST') {
    const newCode = unwrap(await supabase.rpc('regenerate_house_claim_code', {
      requested_house_id: Number(houseClaimCodeMatch[1]),
    }))
    return { claimCode: String(newCode ?? '') } as T
  }

  if (path === '/api/sekretaris/resident-documents/pending-count' && method === 'GET') {
    const { count, error } = await supabase
      .from('resident_documents')
      .select('id', { count: 'exact', head: true })
      .eq('status', 'PENDING')
      .eq('submission_method', 'DIGITAL')
    if (error) throw toError(error)
    if (count === null) throw new Error('Jumlah dokumen digital yang menunggu verifikasi tidak tersedia.')
    return count as T
  }

  if (path === '/api/sekretaris/resident-documents/pending' && method === 'GET') {
    const rows = unwrapRows(await supabase
      .from('resident_documents')
      .select('id, house_id, resident_type, resident_name, document_type, submission_method, object_path, status, review_note, uploaded_at, reviewed_at')
      .eq('status', 'PENDING')
      .eq('submission_method', 'DIGITAL')
      .order('house_id')
      .order('uploaded_at'))
    return rows.map((entry) => {
      const row = entry as Row
      return {
        id: num(row.id),
        houseId: num(row.house_id),
        residentType: str(row.resident_type),
        residentName: str(row.resident_name),
        documentType: str(row.document_type),
        submissionMethod: str(row.submission_method),
        objectPath: optStr(row.object_path),
        status: str(row.status),
        reviewNote: optStr(row.review_note),
        uploadedAt: str(row.uploaded_at),
        reviewedAt: optStr(row.reviewed_at),
      }
    }) as T
  }

  const houseDocumentsMatch = path.match(/^\/api\/sekretaris\/houses\/(\d+)\/documents$/)
  if (houseDocumentsMatch && method === 'GET') {
    const rows = unwrapRows(await supabase.rpc('get_house_resident_document_status', {
      requested_house_id: Number(houseDocumentsMatch[1]),
    }))
    return rows.map((result) => {
      const row = result as Row
      return {
        id: optNum(row.id),
        userId: optStr(row.user_id),
        wargaId: optNum(row.warga_id),
        houseId: num(row.house_id),
        residentType: str(row.resident_type),
        residentName: str(row.resident_name),
        documentType: str(row.document_type),
        submissionMethod: optStr(row.submission_method),
        objectPath: optStr(row.object_path),
        status: optStr(row.status),
        reviewNote: optStr(row.review_note),
        uploadedAt: optStr(row.uploaded_at),
        reviewedAt: optStr(row.reviewed_at),
      }
    }) as T
  }

  if (path === '/api/sekretaris/resident-documents/physical' && method === 'POST') {
    unwrap(await supabase.rpc('submit_resident_document_physical', {
      requested_document_type: String(body.documentType ?? ''),
      requested_user_id: body.userId ? String(body.userId) : null,
      requested_warga_id: body.wargaId ? Number(body.wargaId) : null,
      requested_house_id: Number(body.houseId),
      requested_received: Boolean(body.received),
    }))
    return { message: 'Status penyerahan berkas fisik berhasil diperbarui.' } as T
  }

  const documentReviewMatch = path.match(/^\/api\/sekretaris\/resident-documents\/(\d+)\/review$/)
  if (documentReviewMatch && method === 'POST') {
    unwrap(await supabase.rpc('review_resident_document', {
      requested_document_id: Number(documentReviewMatch[1]),
      requested_status: String(body.status ?? ''),
      requested_note: body.note ? String(body.note) : null,
    }))
    return { message: 'Status dokumen berhasil diperbarui.' } as T
  }

  if (path === '/api/sekretaris/warga/delete' && method === 'POST') {
    const result = unwrap(await supabase.rpc('delete_warga_record', {
      requested_house_id: Number(body.houseId),
      requested_delete_house: Boolean(body.deleteHouse),
    })) as { message?: string; claimCode?: string | null; houseCode?: string }
    return {
      message: result?.message ?? 'Data warga berhasil dihapus.',
      claimCode: result?.claimCode ?? null,
      houseCode: result?.houseCode ?? null,
    } as T
  }

  if (path === '/api/ketua/verification-log' && method === 'GET') {
    const rows = unwrapRows(await supabase.from('v_verification_log').select('*').order('verified_at', { ascending: false }))
    return rows.map((row) => mapPayment(row as Row)) as T
  }

  if (path === '/api/ronda/schedules' && method === 'GET') {
    const rows = unwrapRows(await supabase.from('v_ronda_schedules').select('*').order('sort_order').order('house_code'))
    return rows.map((entry) => {
      const row = entry as Row
      return {
        id: num(row.id),
        dayKey: str(row.day_key),
        dayLabel: str(row.day_label),
        houseId: num(row.house_id),
        houseCode: str(row.house_code),
        blockCode: str(row.block_code),
        houseNumber: str(row.house_number),
        houseIsActive: Boolean(row.house_is_active),
        headName: optStr(row.head_name),
        phoneMasked: optStr(row.phone_masked),
        phone: optStr(row.phone),
        notes: optStr(row.notes),
        createdAt: str(row.created_at),
        sortOrder: Number(row.sort_order ?? 0),
      }
    }) as T
  }

  if (path === '/api/ronda/schedules' && method === 'POST') {
    const newId = unwrap(await supabase.rpc('save_ronda_entry', {
      requested_id: body.id ? Number(body.id) : null,
      requested_day_key: String(body.dayKey),
      requested_house_id: Number(body.houseId),
      requested_notes: typeof body.notes === 'string' && body.notes.trim() ? body.notes.trim() : null,
    }))
    return { id: Number(newId), message: 'Jadwal ronda berhasil disimpan.' } as T
  }

  const deleteRondaMatch = path.match(/^\/api\/ronda\/schedules\/(\d+)$/)
  if (deleteRondaMatch && method === 'DELETE') {
    unwrap(await supabase.rpc('delete_ronda_entry', {
      requested_id: Number(deleteRondaMatch[1]),
    }))
    return { message: 'Jadwal ronda berhasil dihapus.' } as T
  }

  throw new Error(`Operasi Supabase belum didukung: ${method} ${path}`)
}

export function jsonBody(value: unknown): string {
  return JSON.stringify(value)
}
