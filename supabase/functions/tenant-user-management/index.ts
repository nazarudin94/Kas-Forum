import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

type JsonRecord = Record<string, unknown>

class HttpError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function jsonResponse(request: Request, body: unknown, status = 200) {
  const origin = request.headers.get('Origin')
  const allowedOrigins = (Deno.env.get('APP_ORIGINS') ?? '')
    .split(',')
    .map((value) => value.trim())
    .filter(Boolean)
  const headers = new Headers({
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Access-Control-Max-Age': '86400',
    Vary: 'Origin',
    'Content-Type': 'application/json',
  })

  if (origin && allowedOrigins.includes(origin)) {
    headers.set('Access-Control-Allow-Origin', origin)
  }
  return new Response(status === 204 ? null : JSON.stringify(body), { status, headers })
}

function requiredText(value: unknown, label: string, maxLength: number): string {
  if (typeof value !== 'string') throw new HttpError(`${label} tidak valid.`, 400)
  const normalized = value.trim()
  if (!normalized || normalized.length > maxLength) {
    throw new HttpError(`${label} wajib diisi dan maksimal ${maxLength} karakter.`, 400)
  }
  return normalized
}

function positiveInteger(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
}

function validUserId(value: unknown): value is string {
  return typeof value === 'string'
    && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)
}

function userEmail(username: string) {
  return `${username.toLowerCase()}@auth.kaskita.invalid`
}

async function ensureAuthUserTokensNormalized(
  adminClient: ReturnType<typeof createClient>,
  userId: string,
) {
  const { error: normalizeError } = await adminClient.schema('public').rpc('normalize_auth_user_tokens', {
    requested_user_id: userId,
  })
  if (normalizeError) throw normalizeError

  const { data: normalized, error: verifyError } = await adminClient.schema('public').rpc(
    'auth_user_tokens_are_normalized',
    { requested_user_id: userId },
  )
  if (verifyError) throw verifyError
  if (normalized !== true) {
    throw new Error('Supabase Auth masih memiliki kolom token yang NULL setelah normalisasi.')
  }
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') {
    return jsonResponse(request, null, 204)
  }
  if (request.method !== 'POST') {
    return jsonResponse(request, { message: 'Method tidak diizinkan.' }, 405)
  }

  const authorization = request.headers.get('Authorization')
  const url = Deno.env.get('SUPABASE_URL')
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!authorization || !url || !anonKey || !serviceRoleKey) {
    return jsonResponse(request, { message: 'Konfigurasi pengelolaan akun belum lengkap.' }, 500)
  }

  try {
    let body: unknown
    try {
      body = await request.json()
    } catch {
      throw new HttpError('Format permintaan JSON tidak valid.', 400)
    }
    if (!isRecord(body) || typeof body.action !== 'string') {
      throw new HttpError('Aksi pengelolaan akun tidak valid.', 400)
    }

    const schema = 'public'
    const callerClient = createClient(url, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })
    const { data: authData, error: authError } = await callerClient.auth.getUser()
    if (authError || !authData.user) throw new HttpError('Sesi login tidak valid.', 401)

    const { data: caller, error: callerError } = await callerClient
      .from('users')
      .select('role_id, is_active')
      .eq('id', authData.user.id)
      .single()
    if (callerError) throw callerError
    if (!caller) throw new HttpError('Profil pengelola tidak ditemukan.', 403)
    if (!caller.is_active) throw new HttpError('Akun tidak aktif.', 403)

    const { data: role, error: roleError } = await callerClient
      .from('roles')
      .select('role_key')
      .eq('id', caller.role_id)
      .single()
    if (roleError) throw roleError
    if (role.role_key !== 'ADMIN' && role.role_key !== 'SEKRETARIS') {
      throw new HttpError('Fitur ini hanya tersedia untuk ADMIN atau SEKRETARIS.', 403)
    }

    const { data: canManage, error: permissionError } = await callerClient.rpc(
      'has_menu_permission',
      { required_menu: 'arrears', required_action: 'update' },
    )
    if (permissionError) throw permissionError
    if (!canManage) throw new HttpError('Anda tidak memiliki izin mengelola akun penyewa.', 403)

    const adminClient = createClient(url, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })
    const action = body.action

    if (action === 'list' || action === 'create') {
      const houseId = body.houseId
      if (!positiveInteger(houseId)) throw new HttpError('Rumah tidak valid.', 400)
      const { data: house, error: houseError } = await adminClient
        .from('houses')
        .select('id, house_code, occupancy_status, is_active')
        .eq('id', houseId)
        .maybeSingle()
      if (houseError) throw houseError
      if (!house) throw new HttpError('Data rumah tidak ditemukan.', 404)

      if (action === 'list') {
        const { data: tenants, error: tenantError } = await adminClient
          .from('users')
          .select('id, username, full_name, is_active, created_at')
          .eq('house_id', house.id)
          .eq('resident_type', 'TENANT')
          .order('full_name')
        if (tenantError) throw tenantError
        return jsonResponse(request, { tenants: tenants ?? [] })
      }

      if (!house.is_active || house.occupancy_status !== 'RENTED') {
        throw new HttpError('Akun penyewa hanya dapat dibuat untuk rumah aktif berstatus dikontrakan.', 400)
      }

      const username = requiredText(body.username, 'Username', 30)
      if (!/^[A-Za-z0-9._-]{1,30}$/.test(username)) {
        throw new HttpError('Username hanya boleh berisi huruf, angka, titik, garis bawah, atau tanda hubung.', 400)
      }
      const fullName = requiredText(body.fullName, 'Nama lengkap', 120)
      if (typeof body.password !== 'string' || body.password.length < 6 || body.password.length > 72) {
        throw new HttpError('Password harus terdiri dari 6 sampai 72 karakter.', 400)
      }

      const { data: wargaRole, error: wargaRoleError } = await adminClient
        .from('roles')
        .select('id')
        .eq('role_key', 'WARGA')
        .single()
      if (wargaRoleError) throw wargaRoleError
      if (!wargaRole) throw new HttpError('Role WARGA tidak ditemukan.', 500)

      const { data: authResult, error: createAuthError } = await adminClient.auth.admin.createUser({
        email: userEmail(username),
        password: body.password,
        email_confirm: true,
      })
      if (createAuthError) throw new HttpError(`Gagal membuat akun login: ${createAuthError.message}`, 400)
      if (!authResult.user) throw new Error('Supabase Auth tidak mengembalikan akun yang dibuat.')

      try {
        await ensureAuthUserTokensNormalized(adminClient, authResult.user.id)
      } catch (reason) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(authResult.user.id)
        if (cleanupError) {
          console.error('Cleanup Auth setelah normalisasi token gagal:', cleanupError)
          throw new Error('Kolom Auth gagal dinormalisasi dan akun Auth perlu diperiksa secara manual.')
        }
        throw reason
      }

      const { error: insertError } = await adminClient.from('users').insert({
        id: authResult.user.id,
        username,
        full_name: fullName,
        role_id: wargaRole.id,
        warga_id: null,
        house_id: house.id,
        resident_type: 'TENANT',
        is_active: true,
        must_change_password: false,
      })
      if (insertError) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(authResult.user.id)
        if (cleanupError) {
          console.error('Cleanup Auth setelah pembuatan profil penyewa gagal:', cleanupError)
          throw new Error(`Profil penyewa gagal dibuat dan akun Auth perlu diperiksa secara manual: ${insertError.message}`)
        }
        throw insertError
      }

      try {
        await ensureAuthUserTokensNormalized(adminClient, authResult.user.id)
      } catch (reason) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(authResult.user.id)
        if (cleanupError) {
          console.error('Cleanup Auth setelah verifikasi token akhir gagal:', cleanupError)
          throw new Error('Kolom Auth gagal dinormalisasi setelah profil penyewa dibuat dan perlu diperiksa secara manual.')
        }
        throw reason
      }

      return jsonResponse(request, {
        message: `Akun penyewa untuk rumah ${house.house_code} berhasil dibuat.`,
      })
    }

    if (action === 'set-active') {
      const userId = body.userId
      const isActive = body.isActive
      if (!validUserId(userId) || typeof isActive !== 'boolean') {
        throw new HttpError('ID atau status akun tidak valid.', 400)
      }
      const { data: tenant, error: tenantError } = await adminClient
        .from('users')
        .select('id, house_id, resident_type')
        .eq('id', userId)
        .maybeSingle()
      if (tenantError) throw tenantError
      if (!tenant || tenant.resident_type !== 'TENANT') {
        throw new HttpError('Akun penyewa tidak ditemukan.', 404)
      }
      if (isActive) {
        const { data: house, error: houseError } = await adminClient
          .from('houses')
          .select('occupancy_status, is_active')
          .eq('id', tenant.house_id)
          .maybeSingle()
        if (houseError) throw houseError
        if (!house?.is_active || house.occupancy_status !== 'RENTED') {
          throw new HttpError('Akun hanya dapat diaktifkan untuk rumah aktif berstatus dikontrakan.', 400)
        }
      }

      const { error: updateError } = await adminClient
        .from('users')
        .update({ is_active: isActive, updated_at: new Date().toISOString() })
        .eq('id', tenant.id)
      if (updateError) throw updateError
      return jsonResponse(request, {
        message: isActive ? 'Akun penyewa berhasil diaktifkan.' : 'Akun penyewa berhasil dinonaktifkan.',
      })
    }

    throw new HttpError('Aksi pengelolaan akun tidak dikenal.', 400)
  } catch (error) {
    if (error instanceof HttpError) {
      return jsonResponse(request, { message: error.message }, error.status)
    }
    console.error('Pengelolaan akun penyewa gagal:', error)
    const message = error instanceof Error
      ? error.message
      : isRecord(error) && typeof error.message === 'string'
        ? error.message
        : 'Pengelolaan akun penyewa gagal.'
    return jsonResponse(request, { message }, 500)
  }
})
