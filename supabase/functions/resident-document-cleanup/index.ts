import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

type JsonRecord = Record<string, unknown>

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function timingSafeEqualText(a: string, b: string): Promise<boolean> {
  const encoder = new TextEncoder()
  const [hashA, hashB] = await Promise.all([
    crypto.subtle.digest('SHA-256', encoder.encode(a)),
    crypto.subtle.digest('SHA-256', encoder.encode(b)),
  ])
  const bytesA = new Uint8Array(hashA)
  const bytesB = new Uint8Array(hashB)
  let diff = 0
  for (let i = 0; i < bytesA.length; i += 1) {
    diff |= bytesA[i] ^ bytesB[i]
  }
  return diff === 0
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') {
    return jsonResponse({ message: 'Method tidak diizinkan.' }, 405)
  }

  const url = Deno.env.get('SUPABASE_URL')
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  const cleanupSecret = Deno.env.get('RESIDENT_DOCUMENT_CLEANUP_SECRET')
  if (!url || !serviceRoleKey || !cleanupSecret) {
    return jsonResponse({ message: 'Konfigurasi pembersihan dokumen belum lengkap.' }, 500)
  }

  const providedSecret = request.headers.get('x-cleanup-secret') ?? ''
  if (!providedSecret || !(await timingSafeEqualText(providedSecret, cleanupSecret))) {
    return jsonResponse({ message: 'Akses tidak diizinkan.' }, 401)
  }

  try {
    let body: unknown = {}
    try {
      body = await request.json()
    } catch {
      throw new Error('Format permintaan pembersihan tidak valid.')
    }

    const requestedSchemas = isRecord(body) && Array.isArray(body.schemas)
      ? body.schemas
      : ['public']
    if (requestedSchemas.length !== 1 || requestedSchemas[0] !== 'public') {
      return jsonResponse({ message: 'Daftar schema tidak valid.' }, 400)
    }
    const schemas = ['public']

    const adminClient = createClient(url, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    })
    const cutoff = new Date().toISOString()
    let deletedCount = 0

    for (const schema of schemas) {
      const schemaClient = adminClient.schema(schema)

      while (true) {
        const { data: expired, error: queryError } = await schemaClient
          .from('resident_documents')
          .select('id, object_path')
          .lte('retention_until', cutoff)
          .order('retention_until')
          .limit(100)
        if (queryError) throw queryError
        if (!expired?.length) break

        const objectPaths = expired
          .map((document) => document.object_path)
          .filter((objectPath): objectPath is string => typeof objectPath === 'string')
        if (objectPaths.length) {
          const { error: storageError } = await adminClient.storage
            .from('resident-documents')
            .remove(objectPaths)
          if (storageError) throw storageError
        }

        const { error: deleteError } = await schemaClient
          .from('resident_documents')
          .delete()
          .in('id', expired.map((document) => document.id))
        if (deleteError) throw deleteError

        deletedCount += expired.length
      }
    }

    return jsonResponse({ deletedCount })
  } catch (error) {
    console.error('Pembersihan dokumen warga gagal:', error)
    return jsonResponse({ message: 'Pembersihan dokumen warga gagal.' }, 500)
  }
})
