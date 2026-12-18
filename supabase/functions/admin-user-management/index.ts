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

function positiveInteger(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
}

function validUserId(value: unknown): value is string {
  return typeof value === 'string'
    && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)
}

function normalizedUsername(value: unknown) {
  if (typeof value !== 'string') throw new HttpError('Username tidak valid.', 400)
  const username = value.trim()
  if (!/^[A-Za-z0-9._-]{1,30}$/.test(username)) {
    throw new HttpError('Username hanya boleh berisi huruf, angka, titik, garis bawah, atau tanda hubung (maksimal 30 karakter).', 400)
  }
  return username
}

function normalizedFullName(value: unknown) {
  if (typeof value !== 'string') throw new HttpError('Nama lengkap tidak valid.', 400)
  const fullName = value.trim()
  if (!fullName || fullName.length > 120) {
    throw new HttpError('Nama lengkap wajib diisi dan maksimal 120 karakter.', 400)
  }
  return fullName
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

async function validateRoleAndWarga(
  adminClient: ReturnType<typeof createClient>,
  roleId: number,
  wargaId: number | null,
  existingUserId?: string,
) {
  const { data: role, error: roleError } = await adminClient
    .from('roles')
    .select('id, role_key')
    .eq('id', roleId)
    .maybeSingle()
  if (roleError) throw roleError
  if (!role) throw new HttpError('Role tidak ditemukan.', 400)

  if (role.role_key === 'WARGA') {
    if (wargaId === null) throw new HttpError('Role WARGA harus terhubung ke data warga.', 400)
    const { data: resident, error: residentError } = await adminClient
      .from('warga')
      .select('id')
      .eq('id', wargaId)
      .maybeSingle()
    if (residentError) throw residentError
    if (!resident) throw new HttpError('Data warga tidak ditemukan.', 400)

    let accountQuery = adminClient
      .from('users')
      .select('id')
      .eq('warga_id', wargaId)
    if (existingUserId) accountQuery = accountQuery.neq('id', existingUserId)
    const { data: existingAccount, error: accountError } = await accountQuery.maybeSingle()
    if (accountError) throw accountError
    if (existingAccount) throw new HttpError('Data warga tersebut sudah terhubung ke akun lain.', 409)
  } else if (wargaId !== null) {
    throw new HttpError('Role selain WARGA tidak boleh memiliki data warga.', 400)
  }

  return role
}

async function restoreEmail(
  adminClient: ReturnType<typeof createClient>,
  userId: string,
  username: string,
) {
  const { error } = await adminClient.auth.admin.updateUserById(userId, {
    email: userEmail(username),
    email_confirm: true,
  })
  if (error) throw error
}

Deno.serve(async (request) => {
  const corsHeaders = getCorsHeaders(request)
  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders })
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

    const schema = 'public'
    const callerClient = createClient(url, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })
    const { data: callerData, error: callerError } = await callerClient.auth.getUser()
    if (callerError || !callerData.user) {
      throw new HttpError('Sesi login tidak valid.', 401)
    }

    const { data: profile, error: profileError } = await callerClient
      .from('users')
      .select('role_id, is_active')
      .eq('id', callerData.user.id)
      .single()
    if (profileError) throw profileError
    if (!profile.is_active) throw new HttpError('Akun tidak aktif.', 403)

    const { data: callerRole, error: roleError } = await callerClient
      .from('roles')
      .select('role_key')
      .eq('id', profile.role_id)
      .single()
    if (roleError) throw roleError
    if (callerRole.role_key !== 'ADMIN') {
      throw new HttpError('Fitur ini hanya tersedia untuk ADMIN.', 403)
    }

    if (!isRecord(body) || typeof body.action !== 'string') {
      throw new HttpError('Aksi pengelolaan akun tidak valid.', 400)
    }

    const requiredAction = body.action === 'create'
      ? 'create'
      : body.action === 'delete'
        ? 'delete'
        : 'update'

    const { data: allowed, error: permissionError } = await callerClient.rpc('has_menu_permission', {
      required_menu: 'rbac',
      required_action: requiredAction,
    })
    if (permissionError) throw permissionError
    if (!allowed) throw new HttpError('Anda tidak memiliki akses mengelola akun.', 403)

    const adminClient = createClient(url, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })

    if (body.action === 'create') {
      const username = normalizedUsername(body.username)
      const fullName = normalizedFullName(body.fullName)
      if (typeof body.password !== 'string' || body.password.length < 6 || body.password.length > 72) {
        throw new HttpError('Password sementara harus terdiri dari 6 sampai 72 karakter.', 400)
      }
      if (!positiveInteger(body.roleId)) throw new HttpError('Role tidak valid.', 400)
      if (typeof body.isActive !== 'boolean') throw new HttpError('Status akun tidak valid.', 400)
      const wargaId = body.wargaId === null ? null : body.wargaId
      if (wargaId !== null && !positiveInteger(wargaId)) throw new HttpError('Data warga tidak valid.', 400)
      const role = await validateRoleAndWarga(adminClient, body.roleId, wargaId)
      const { data: authResult, error: authError } = await adminClient.auth.admin.createUser({
        email: userEmail(username),
        password: body.password,
        email_confirm: true,
      })
      if (authError) throw authError
      if (!authResult.user) throw new Error('Supabase Auth tidak mengembalikan akun yang dibuat.')

      try {
        await ensureAuthUserTokensNormalized(adminClient, authResult.user.id)
      } catch (reason) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(authResult.user.id)
        if (cleanupError) {
          console.error('Cleanup Auth setelah verifikasi token gagal:', cleanupError)
          throw new Error('Akun Auth gagal dinormalisasi dan perlu diperiksa secara manual.')
        }
        throw reason
      }

      const { error: insertError } = await adminClient.from('users').insert({
        id: authResult.user.id,
        username,
        full_name: fullName,
        role_id: role.id,
        warga_id: wargaId,
        is_active: body.isActive,
        must_change_password: true,
      })
      if (insertError) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(authResult.user.id)
        if (cleanupError) {
          console.error('Cleanup Auth setelah pembuatan profil gagal:', cleanupError)
          throw new Error(`Profil gagal dibuat dan akun Auth perlu diperiksa secara manual: ${insertError.message}`)
        }
        throw insertError
      }

      try {
        await ensureAuthUserTokensNormalized(adminClient, authResult.user.id)
      } catch (reason) {
        const { error: cleanupError } = await adminClient.auth.admin.deleteUser(authResult.user.id)
        if (cleanupError) {
          console.error('Cleanup Auth setelah verifikasi token akhir gagal:', cleanupError)
          throw new Error('Akun Auth gagal dinormalisasi setelah profil dibuat dan perlu diperiksa manual.')
        }
        throw reason
      }

      return jsonResponse(request, { message: 'Pengguna berhasil dibuat.' })
    }

    if (body.action === 'update') {
      if (!validUserId(body.userId)) throw new HttpError('ID pengguna tidak valid.', 400)
      const username = normalizedUsername(body.username)
      const fullName = normalizedFullName(body.fullName)
      if (!positiveInteger(body.roleId)) throw new HttpError('Role tidak valid.', 400)
      const wargaId = body.wargaId === null ? null : body.wargaId
      if (wargaId !== null && !positiveInteger(wargaId)) throw new HttpError('Data warga tidak valid.', 400)
      await validateRoleAndWarga(adminClient, body.roleId, wargaId, body.userId)

      const { data: target, error: targetError } = await adminClient
        .from('users')
        .select('id, username, full_name, role_id, warga_id, resident_type')
        .eq('id', body.userId)
        .maybeSingle()
      if (targetError) throw targetError
      if (!target) throw new HttpError('Profil pengguna tidak ditemukan.', 404)
      if (target.resident_type === 'TENANT') {
        throw new HttpError('Akun penyewa dikelola dari administrasi warga pada rumah terkait.', 403)
      }
      if (target.id === callerData.user.id && target.role_id !== body.roleId) {
        throw new HttpError('Anda tidak dapat mengubah role akun sendiri.', 400)
      }

      const emailChanged = target.username.toLowerCase() !== username.toLowerCase()
      if (emailChanged) {
        const { error: emailError } = await adminClient.auth.admin.updateUserById(target.id, {
          email: userEmail(username),
          email_confirm: true,
        })
        if (emailError) throw emailError
      }

      const { error: profileUpdateError } = await adminClient
        .from('users')
        .update({ username, full_name: fullName, updated_at: new Date().toISOString() })
        .eq('id', target.id)
      if (profileUpdateError) {
        if (emailChanged) {
          try {
            await restoreEmail(adminClient, target.id, target.username)
          } catch (rollbackError) {
            console.error('Rollback email setelah update profil gagal:', rollbackError)
            throw new Error(`Profil gagal diperbarui dan email Auth perlu diperiksa manual: ${profileUpdateError.message}`)
          }
        }
        throw profileUpdateError
      }

      const { error: assignmentError } = await callerClient.rpc('assign_user_role', {
        requested_user_id: target.id,
        requested_role_id: body.roleId,
        requested_warga_id: wargaId,
      })
      if (assignmentError) {
        const { error: rollbackError } = await adminClient
          .from('users')
          .update({
            username: target.username,
            full_name: target.full_name,
            updated_at: new Date().toISOString(),
          })
          .eq('id', target.id)
        if (emailChanged) {
          try {
            await restoreEmail(adminClient, target.id, target.username)
          } catch (emailRollbackError) {
            console.error('Rollback email setelah role gagal diperbarui:', emailRollbackError)
            throw new Error(`Role gagal diperbarui dan email Auth perlu diperiksa manual: ${assignmentError.message}`)
          }
        }
        if (rollbackError) {
          console.error('Rollback profil setelah role gagal diperbarui:', rollbackError)
          throw new Error(`Role gagal diperbarui dan profil perlu diperiksa manual: ${assignmentError.message}`)
        }
        throw assignmentError
      }

      return jsonResponse(request, { message: 'Profil dan role pengguna berhasil diperbarui.' })
    }

    if (body.action === 'reset-password') {
      if (!validUserId(body.userId)) throw new HttpError('ID pengguna tidak valid.', 400)
      if (body.userId === callerData.user.id) {
        throw new HttpError('Gunakan alur pemulihan akun untuk mereset password sendiri.', 400)
      }
      const resetPassword = Deno.env.get('DEFAULT_RESET_PASSWORD')
      if (!resetPassword) {
        throw new HttpError('Secret DEFAULT_RESET_PASSWORD belum dikonfigurasi.', 500)
      }

      const { data: target, error: targetError } = await adminClient
        .from('users')
        .select('id, resident_type, roles!inner(role_key)')
        .eq('id', body.userId)
        .maybeSingle()
      if (targetError) throw targetError
      if (!target) throw new HttpError('Profil pengguna tidak ditemukan.', 404)
      if (target.roles.role_key === 'WARGA') {
        throw new HttpError('Gunakan reset password warga untuk akun dengan role WARGA.', 400)
      }
      if (target.resident_type === 'TENANT') {
        throw new HttpError('Akun penyewa dikelola dari administrasi warga pada rumah terkait.', 403)
      }

      const { error: authError } = await adminClient.auth.admin.updateUserById(target.id, {
        password: resetPassword,
      })
      if (authError) throw authError

      const { error: profileError } = await adminClient
        .from('users')
        .update({ must_change_password: true, updated_at: new Date().toISOString() })
        .eq('id', target.id)
      if (profileError) {
        throw new Error(`Password sudah diatur ulang, tetapi status profil gagal diperbarui: ${profileError.message}`)
      }

      return jsonResponse(request, {
        message: 'Password pengguna berhasil direset.',
        temporaryPassword: resetPassword,
      })
    }

    if (body.action === 'delete') {
      if (!validUserId(body.userId)) throw new HttpError('ID pengguna tidak valid.', 400)
      if (body.userId === callerData.user.id) {
        throw new HttpError('Anda tidak dapat menghapus akun sendiri.', 400)
      }

      const { data: target, error: targetError } = await adminClient
        .from('users')
        .select('id, role_id, is_active, resident_type, roles!inner(role_key)')
        .eq('id', body.userId)
        .maybeSingle()
      if (targetError) throw targetError
      if (!target) throw new HttpError('Profil pengguna tidak ditemukan.', 404)
      if (target.resident_type === 'TENANT') {
        throw new HttpError('Akun penyewa dikelola dari administrasi warga pada rumah terkait.', 403)
      }

      if (target.roles.role_key === 'ADMIN' && target.is_active) {
        const { count, error: adminCountError } = await adminClient
          .from('users')
          .select('id', { count: 'exact', head: true })
          .eq('role_id', target.role_id)
          .eq('is_active', true)
        if (adminCountError) throw adminCountError
        if ((count ?? 0) <= 1) {
          throw new HttpError('ADMIN aktif terakhir tidak dapat dihapus.', 409)
        }
      }

      const [submittedPayments, verifiedPayments, receivedPayments, createdExpenses, createdFunds, reviewedDocuments] = await Promise.all([
        adminClient.from('payments').select('id').eq('submitted_by', target.id).limit(1),
        adminClient.from('payments').select('id').eq('verified_by', target.id).limit(1),
        adminClient.from('payments').select('id').eq('treasury_received_by', target.id).limit(1),
        adminClient.from('expenses').select('id').eq('created_by', target.id).limit(1),
        adminClient.from('finance_funds').select('id').eq('created_by', target.id).limit(1),
        adminClient.from('resident_documents').select('id').eq('reviewed_by', target.id).limit(1),
      ])
      const historyResults = [submittedPayments, verifiedPayments, receivedPayments, createdExpenses, createdFunds, reviewedDocuments]
      const historyError = historyResults.find((result) => result.error)?.error
      if (historyError) throw historyError
      if (historyResults.some((result) => result.data?.length)) {
        throw new HttpError(
          'Akun tercatat pada riwayat transaksi atau aktivitas, jadi tidak dapat dihapus. Nonaktifkan akun agar riwayat tetap utuh.',
          409,
        )
      }

      const { data: residentDocuments, error: documentsError } = target.roles.role_key === 'WARGA'
        ? await adminClient.from('resident_documents').select('object_path').eq('user_id', target.id)
        : { data: [], error: null }
      if (documentsError) throw documentsError
      if (!residentDocuments) throw new Error('Daftar dokumen warga tidak dikembalikan Supabase.')

      const { error: authDeleteError } = await adminClient.auth.admin.deleteUser(target.id)
      if (authDeleteError) throw authDeleteError

      if (residentDocuments.length) {
        const objectPaths = residentDocuments
          .map((document) => document.object_path)
          .filter((objectPath): objectPath is string => typeof objectPath === 'string')
        if (objectPaths.length) {
          const { error: storageError } = await adminClient.storage
            .from('resident-documents')
            .remove(objectPaths)
          if (storageError) {
            console.error('Pembersihan berkas digital setelah penghapusan akun gagal:', storageError)
            throw new Error('Akun sudah dihapus, tetapi berkas digital gagal dibersihkan. Minta administrator memeriksa bucket resident-documents.')
          }
        }

        const { error: metadataError } = await adminClient
          .from('resident_documents')
          .delete()
          .eq('user_id', target.id)
        if (metadataError) {
          console.error('Pembersihan metadata dokumen setelah penghapusan akun gagal:', metadataError)
          throw new Error('Akun sudah dihapus dan file storage terhapus, tetapi metadata dokumen gagal dibersihkan.')
        }
      }

      return jsonResponse(request, {
        message: 'Akun dan profil login berhasil dihapus. Data rumah/warga dan riwayat keuangan tetap dipertahankan.',
      })
    }

    if (body.action === 'set-active') {
      if (!validUserId(body.userId) || typeof body.isActive !== 'boolean') {
        throw new HttpError('ID atau status pengguna tidak valid.', 400)
      }
      if (body.userId === callerData.user.id && !body.isActive) {
        throw new HttpError('Anda tidak dapat menonaktifkan akun sendiri.', 400)
      }
      const { error: activeError } = await callerClient.rpc('set_user_active', {
        requested_user_id: body.userId,
        requested_is_active: body.isActive,
      })
      if (activeError) throw activeError
      return jsonResponse(request, {
        message: body.isActive ? 'Pengguna berhasil diaktifkan.' : 'Pengguna berhasil dinonaktifkan.',
      })
    }

    throw new HttpError('Aksi pengelolaan akun tidak dikenal.', 400)
  } catch (error) {
    if (error instanceof HttpError) {
      return jsonResponse(request, { message: error.message }, error.status)
    }
    console.error('Pengelolaan akun gagal:', error)
    return jsonResponse(request, {
      message: error instanceof Error ? error.message : 'Pengelolaan akun gagal.',
    }, 500)
  }
})
