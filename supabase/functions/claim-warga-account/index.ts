import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

type JsonRecord = Record<string, unknown>

class HttpError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

function getCorsHeaders(request: Request) {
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
  })

  if (origin && allowedOrigins.includes(origin)) {
    headers.set('Access-Control-Allow-Origin', origin)
  }
  return headers
}

function jsonResponse(request: Request, body: unknown, status = 200) {
  const headers = getCorsHeaders(request)
  headers.set('Content-Type', 'application/json')
  return new Response(JSON.stringify(body), { status, headers })
}

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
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
  const corsHeaders = getCorsHeaders(request)
  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders })
  }
  if (request.method !== 'POST') {
    return jsonResponse(request, { message: 'Method tidak diizinkan.' }, 405)
  }

  const url = Deno.env.get('SUPABASE_URL')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if (!url || !serviceRoleKey) {
    return jsonResponse(request, { message: 'Konfigurasi server belum lengkap.' }, 500)
  }

  try {
    let body: unknown
    try {
      body = await request.json()
    } catch {
      throw new HttpError('Format permintaan tidak valid.', 400)
    }
    if (!isRecord(body)) {
      throw new HttpError('Data aktivasi tidak valid.', 400)
    }

    const schema = 'public'

    const houseId = Number(body.houseId)
    if (!Number.isSafeInteger(houseId) || houseId <= 0) {
      throw new HttpError('Pilih nomor rumah yang valid.', 400)
    }

    const claimCode = typeof body.claimCode === 'string' ? body.claimCode.trim().toUpperCase() : ''
    if (!/^[A-HJ-NP-Z2-9]{6}$/.test(claimCode)) {
      throw new HttpError('Kode klaim harus terdiri dari 6 karakter huruf/angka dari pengurus.', 400)
    }

    const fullName = typeof body.fullName === 'string' ? body.fullName.trim() : ''
    if (!fullName || fullName.length > 120) {
      throw new HttpError('Nama lengkap kepala warga wajib diisi (maksimal 120 karakter).', 400)
    }

    const occupancyStatus = body.occupancyStatus === 'RENTED' ? 'RENTED' : body.occupancyStatus === 'OWNER_OCCUPIED' ? 'OWNER_OCCUPIED' : body.occupancyStatus === 'VACANT' ? 'VACANT' : null
    if (!occupancyStatus) {
      throw new HttpError('Status hunian tidak valid.', 400)
    }

    const rawOwnerPhone = typeof body.ownerPhone === 'string' ? body.ownerPhone.trim() : ''
    const ownerPhone = occupancyStatus === 'RENTED' && rawOwnerPhone ? rawOwnerPhone : null
    if (ownerPhone !== null && !/^[0-9+() -]{6,30}$/.test(ownerPhone)) {
      throw new HttpError('Format nomor WhatsApp/telepon pemilik tidak valid (6–30 digit).', 400)
    }

    const rawPhone = typeof body.phone === 'string' ? body.phone.trim() : ''
    const phone = rawPhone ? rawPhone : null
    if (phone !== null && !/^[0-9+() -]{6,30}$/.test(phone)) {
      throw new HttpError('Format nomor WhatsApp/telepon tidak valid (6–30 digit).', 400)
    }

    const password = typeof body.password === 'string' ? body.password : ''
    if (password.length < 6 || password.length > 72) {
      throw new HttpError('Password harus terdiri dari minimal 6 karakter.', 400)
    }

    const adminClient = createClient(url, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })

    const { data: house, error: houseError } = await adminClient
      .from('houses')
      .select('id, house_code, is_active')
      .eq('id', houseId)
      .maybeSingle()
    if (houseError) throw houseError
    if (!house || !house.is_active) {
      throw new HttpError('Data rumah tidak ditemukan atau tidak aktif.', 404)
    }

    const { data: claimRow, error: claimError } = await adminClient
      .from('house_claim_codes')
      .select('house_id, claim_code, failed_attempts, locked_until')
      .eq('house_id', house.id)
      .maybeSingle()
    if (claimError) throw claimError
    if (!claimRow) {
      throw new HttpError('Rumah ini sudah aktif atau belum memiliki kode klaim. Hubungi pengurus blok.', 400)
    }

    if (claimRow.locked_until && new Date(claimRow.locked_until).getTime() > Date.now()) {
      throw new HttpError('Terlalu banyak percobaan kode salah. Coba lagi dalam 15 menit atau minta kode baru ke pengurus.', 429)
    }

    if (claimRow.claim_code !== claimCode) {
      const nextAttempts = (claimRow.failed_attempts ?? 0) + 1
      const lockedUntil = nextAttempts >= 5
        ? new Date(Date.now() + 15 * 60 * 1000).toISOString()
        : null
      await adminClient
        .from('house_claim_codes')
        .update({
          failed_attempts: nextAttempts,
          locked_until: lockedUntil,
          updated_at: new Date().toISOString(),
        })
        .eq('house_id', house.id)
      throw new HttpError('Kode klaim tidak sesuai untuk rumah tersebut.', 400)
    }

    const { data: warga, error: wargaError } = await adminClient
      .from('warga')
      .select('id')
      .eq('house_id', house.id)
      .maybeSingle()
    if (wargaError) throw wargaError
    if (!warga) {
      throw new HttpError('Data warga untuk rumah ini belum tersedia.', 400)
    }

    const { data: wargaRole, error: roleError } = await adminClient
      .from('roles')
      .select('id')
      .eq('role_key', 'WARGA')
      .single()
    if (roleError || !wargaRole) {
      throw new HttpError('Role WARGA tidak ditemukan di sistem.', 500)
    }

    const { data: existingUser, error: existingUserError } = await adminClient
      .from('users')
      .select('id, username')
      .eq('warga_id', warga.id)
      .maybeSingle()
    if (existingUserError) throw existingUserError

    let loginUsername = house.house_code

    // Konsumsi kode klaim secara atomik sebelum menyentuh Auth agar dua request bersamaan tidak bisa mengklaim rumah yang sama
    const { data: consumedCode, error: consumeCodeError } = await adminClient
      .from('house_claim_codes')
      .delete()
      .eq('house_id', house.id)
      .eq('claim_code', claimCode)
      .select('house_id')
      .maybeSingle()
    if (consumeCodeError) throw consumeCodeError
    if (!consumedCode) {
      throw new HttpError('Kode klaim sudah digunakan atau tidak lagi berlaku.', 409)
    }

    let createdAuthUserId: string | null = null
    let userProfileFinalized = false

    try {
      if (existingUser) {
        loginUsername = existingUser.username
        const { error: updateAuthError } = await adminClient.auth.admin.updateUserById(existingUser.id, {
          password,
          email_confirm: true,
        })
        if (updateAuthError) throw updateAuthError

        await ensureAuthUserTokensNormalized(adminClient, existingUser.id)

        const { error: updateUserError } = await adminClient
          .from('users')
          .update({
            full_name: fullName,
            is_active: true,
            must_change_password: false,
            updated_at: new Date().toISOString(),
          })
          .eq('id', existingUser.id)
        if (updateUserError) throw updateUserError
        userProfileFinalized = true

        await ensureAuthUserTokensNormalized(adminClient, existingUser.id)
      } else {
        const { data: authResult, error: createAuthError } = await adminClient.auth.admin.createUser({
          email: userEmail(loginUsername),
          password,
          email_confirm: true,
        })
        if (createAuthError) {
          throw new HttpError(`Gagal membuat akun login (${loginUsername}): ${createAuthError.message}`, 400)
        }
        if (!authResult.user) {
          throw new Error('Supabase Auth tidak mengembalikan akun baru.')
        }
        createdAuthUserId = authResult.user.id

        await ensureAuthUserTokensNormalized(adminClient, createdAuthUserId)

        const { error: insertUserError } = await adminClient.from('users').insert({
          id: createdAuthUserId,
          username: loginUsername,
          full_name: fullName,
          role_id: wargaRole.id,
          warga_id: warga.id,
          is_active: true,
          must_change_password: false,
        })
        if (insertUserError) throw insertUserError
        userProfileFinalized = true

        await ensureAuthUserTokensNormalized(adminClient, createdAuthUserId)
      }

      const [{ error: updateWargaError }, { error: piiPhoneError }, { error: updateHouseError }] = await Promise.all([
        adminClient.from('warga').update({ head_name: fullName }).eq('id', warga.id),
        adminClient.rpc('admin_save_warga_pii_phone', { target_warga_id: warga.id, requested_phone: phone }),
        adminClient.from('houses').update({ occupancy_status: occupancyStatus, owner_phone: ownerPhone }).eq('id', house.id),
      ])
      if (updateWargaError) throw updateWargaError
      if (piiPhoneError) throw piiPhoneError
      if (updateHouseError) throw updateHouseError
    } catch (claimErr) {
      let authCleaned = createdAuthUserId === null
      if (createdAuthUserId) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(createdAuthUserId)
        if (cleanupError) {
          console.error('Cleanup Auth setelah gagal aktivasi warga:', cleanupError)
        } else {
          authCleaned = true
        }
      }
      if (!userProfileFinalized && authCleaned) {
        const { error: restoreCodeError } = await adminClient.from('house_claim_codes').insert({
          house_id: house.id,
          claim_code: claimCode,
          failed_attempts: 0,
          locked_until: null,
        })
        if (restoreCodeError) {
          console.error('Rollback kode klaim gagal:', restoreCodeError)
        }
      }
      throw claimErr
    }

    return jsonResponse(request, {
      username: loginUsername,
      houseCode: house.house_code,
      message: 'Akun warga berhasil diaktifkan.',
    })
  } catch (error) {
    if (error instanceof HttpError) {
      return jsonResponse(request, { message: error.message }, error.status)
    }
    console.error('claim-warga-account gagal:', error)
    return jsonResponse(request, {
      message: error instanceof Error ? error.message : 'Aktivasi akun gagal diproses.',
    }, 500)
  }
})
