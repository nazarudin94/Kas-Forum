import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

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

Deno.serve(async (request) => {
  const corsHeaders = getCorsHeaders(request)
  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: corsHeaders })
  }

  if (request.method !== 'POST') {
    return jsonResponse(request, { message: 'Method tidak diizinkan.' }, 405)
  }

  const authorization = request.headers.get('Authorization')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  const resetPassword = Deno.env.get('DEFAULT_RESET_PASSWORD')
  if (!authorization || !serviceRoleKey || !resetPassword) {
    return jsonResponse(request, { message: 'Konfigurasi reset password belum lengkap.' }, 500)
  }

  try {
    let requestBody: { userId?: string; wargaId?: number }
    try {
      requestBody = await request.json() as { userId?: string; wargaId?: number }
    } catch {
      return jsonResponse(request, { message: 'Format permintaan JSON tidak valid.' }, 400)
    }
    const schema = 'public'
    const url = Deno.env.get('SUPABASE_URL')!
    const anonKey = Deno.env.get('SUPABASE_ANON_KEY')!
    const callerClient = createClient(url, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })
    const { data: callerData, error: callerError } = await callerClient.auth.getUser()
    if (callerError || !callerData.user) {
      return jsonResponse(request, { message: 'Sesi login tidak valid.' }, 401)
    }

    const { data: allowed, error: permissionError } = await callerClient.rpc(
      'has_menu_permission',
      { required_menu: 'user_password_reset', required_action: 'create' },
    )
    if (permissionError) throw permissionError
    if (!allowed) {
      return jsonResponse(request, { message: 'Anda tidak memiliki akses.' }, 403)
    }

    const adminClient = createClient(url, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      db: { schema },
    })
    const hasUserId = typeof requestBody.userId === 'string'
    const hasWargaId = Number.isSafeInteger(requestBody.wargaId) && Number(requestBody.wargaId) > 0
    if (hasUserId === hasWargaId) {
      return jsonResponse(request, { message: 'ID akun warga tidak valid.' }, 400)
    }
    if (hasUserId && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(requestBody.userId!)) {
      return jsonResponse(request, { message: 'ID akun warga tidak valid.' }, 400)
    }

    const targetQuery = adminClient
      .from('users')
      .select('id, resident_type, roles!inner(role_key)')
    const { data: target, error: targetError } = hasWargaId
      ? await targetQuery
        .eq('warga_id', requestBody.wargaId!)
        .eq('resident_type', 'OWNER')
        .eq('is_active', true)
        .maybeSingle()
      : await targetQuery
        .eq('id', requestBody.userId!)
        .eq('is_active', true)
        .maybeSingle()
    if (targetError) throw targetError
    if (!target) {
      return jsonResponse(request, { message: 'Akun warga aktif tidak ditemukan.' }, 404)
    }
    if (
      target.roles.role_key !== 'WARGA'
      || !['OWNER', 'TENANT'].includes(target.resident_type)
    ) {
      return jsonResponse(request, { message: 'Reset password hanya diizinkan untuk akun warga aktif.' }, 400)
    }

    const { error: authError } = await adminClient.auth.admin.updateUserById(target.id, {
      password: resetPassword,
    })
    if (authError) throw authError

    const { error: profileError } = await adminClient
      .from('users')
      .update({ must_change_password: true, updated_at: new Date().toISOString() })
      .eq('id', target.id)
    if (profileError) throw profileError

    return jsonResponse(request, {
      message: 'Password warga berhasil direset.',
      temporaryPassword: resetPassword,
    })
  } catch (error) {
    console.error('Reset password warga gagal:', error)
    return jsonResponse(request, {
      message: error instanceof Error ? error.message : 'Reset password warga gagal.',
    }, 500)
  }
})
