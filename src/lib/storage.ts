import { getSupabase } from './supabase'
import { safeProofUrl } from './format'
import type { ResidentDocumentType } from '../types'

const RESIDENT_DOCUMENT_MAX_BYTES = 300 * 1024
const RESIDENT_DOCUMENT_MAX_INPUT_BYTES = 10 * 1024 * 1024

/**
 * Kompresi gambar client-side menjadi format WebP berkualitas tinggi dengan ukuran berkas kecil (~80-150 KB).
 * Membatasi dimensi maksimum (default 1280px) dan kualitas 0.82.
 */
export async function compressImageToWebP(
  file: File,
  maxDimension = 1280,
  quality = 0.82
): Promise<Blob> {
  // Jika file sudah webp dan ukurannya kecil (< 200KB), gunakan langsung
  if (file.type === 'image/webp' && file.size < 200 * 1024) {
    return file
  }

  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onerror = () => reject(new Error('Gagal membaca berkas gambar.'))
    reader.onload = () => {
      const img = new Image()
      img.onerror = () => reject(new Error('Berkas gambar tidak dapat dibuka.'))
      img.onload = () => {
        let width = img.width
        let height = img.height

        if (width > maxDimension || height > maxDimension) {
          if (width > height) {
            height = Math.round((height * maxDimension) / width)
            width = maxDimension
          } else {
            width = Math.round((width * maxDimension) / height)
            height = maxDimension
          }
        }

        const canvas = document.createElement('canvas')
        canvas.width = width
        canvas.height = height

        const ctx = canvas.getContext('2d')
        if (!ctx) {
          reject(new Error('Gagal memproses gambar pada canvas.'))
          return
        }

        // Background putih untuk gambar dengan transparansi (misal PNG logo/struk)
        ctx.fillStyle = '#FFFFFF'
        ctx.fillRect(0, 0, width, height)
        ctx.drawImage(img, 0, 0, width, height)

        canvas.toBlob(
          (blob) => {
            if (!blob) {
              reject(new Error('Gagal mengompresi gambar ke WebP.'))
              return
            }
            resolve(blob)
          },
          'image/webp',
          quality
        )
      }
      img.src = reader.result as string
    }
    reader.readAsDataURL(file)
  })
}

/**
 * Unggah bukti pembayaran terkompresi ke private bucket Supabase Storage `payment-proofs`.
 * Jalur berkas: payment-proofs/<userId>/<timestamp>-<random>.webp
 * Mengembalikan path relatif di storage, misalnya: `${userId}/17171717-abcd.webp`
 */
export async function uploadPaymentProof(file: File): Promise<string> {
  const supabase = getSupabase()
  const { data: authData, error: authErr } = await supabase.auth.getUser()
  if (authErr || !authData.user) {
    throw new Error('Sesi login telah berakhir. Silakan login kembali.')
  }

  const userId = authData.user.id
  const compressedBlob = await compressImageToWebP(file)

  const timestamp = Date.now()
  const randomSuffix = Math.random().toString(36).substring(2, 8)
  const filePath = `${userId}/${timestamp}-${randomSuffix}.webp`

  const { error: uploadErr } = await supabase.storage
    .from('payment-proofs')
    .upload(filePath, compressedBlob, {
      contentType: 'image/webp',
      cacheControl: '31536000', // 1 tahun
      upsert: false,
    })

  if (uploadErr) {
    throw new Error(`Gagal mengunggah foto bukti pembayaran: ${uploadErr.message}`)
  }

  return filePath
}

export async function uploadResidentDocument(file: File, documentType: ResidentDocumentType): Promise<void> {
  if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) {
    throw new Error('Pilih berkas gambar JPG, PNG, atau WebP.')
  }
  if (file.size > RESIDENT_DOCUMENT_MAX_INPUT_BYTES) {
    throw new Error('Ukuran gambar sebelum kompresi maksimal 10 MB.')
  }

  const attempts = [
    { dimension: 1600, quality: 0.82 },
    { dimension: 1400, quality: 0.72 },
    { dimension: 1200, quality: 0.62 },
    { dimension: 1000, quality: 0.52 },
  ]
  let compressedBlob: Blob | null = null
  for (const attempt of attempts) {
    compressedBlob = await compressImageToWebP(file, attempt.dimension, attempt.quality)
    if (compressedBlob.size <= RESIDENT_DOCUMENT_MAX_BYTES) break
  }
  if (!compressedBlob || compressedBlob.size > RESIDENT_DOCUMENT_MAX_BYTES) {
    throw new Error('Gambar tidak dapat dikompresi hingga batas 300 KB. Coba foto ulang dengan resolusi lebih rendah.')
  }

  const supabase = getSupabase()
  const { data: authData, error: authError } = await supabase.auth.getUser()
  if (authError || !authData.user) {
    throw new Error('Sesi login telah berakhir. Silakan login kembali.')
  }

  const objectPath = `public/${authData.user.id}/${documentType}.webp`
  const { error: uploadError } = await supabase.storage
    .from('resident-documents')
    .upload(objectPath, compressedBlob, {
      contentType: 'image/webp',
      cacheControl: '0',
      upsert: true,
    })
  if (uploadError) {
    throw new Error(`Gagal mengunggah dokumen ${documentType}: ${uploadError.message}`)
  }

  const { error: saveError } = await supabase.rpc('save_resident_document', {
    requested_document_type: documentType,
    requested_object_path: objectPath,
  })
  if (saveError) {
    throw new Error(`Gagal menyimpan metadata dokumen ${documentType}: ${saveError.message}`)
  }
}

export async function getResidentDocumentSignedUrl(objectPath: string): Promise<string> {
  const { data, error } = await getSupabase().storage
    .from('resident-documents')
    .createSignedUrl(objectPath, 300)
  if (error || !data?.signedUrl) {
    throw new Error(`Gagal membuka dokumen: ${error?.message ?? 'URL aman tidak tersedia.'}`)
  }
  return data.signedUrl
}

/**
 * Mendapatkan signed URL sementara (valid 1 jam) untuk melihat bukti pembayaran privat dari Supabase Storage.
 * Jika URL adalah link eksternal (http/https biasa atau blob), fungsi langsung mengembalikannya.
 */
export async function getProofSignedUrl(proofPathOrUrl: string): Promise<string | null> {
  if (!proofPathOrUrl) return null

  // Jika URL publik/eksternal standar
  if (proofPathOrUrl.startsWith('blob:')) {
    return proofPathOrUrl
  }
  if (proofPathOrUrl.startsWith('http://') || proofPathOrUrl.startsWith('https://')) {
    return safeProofUrl(proofPathOrUrl)
  }

  // Jika berupa path di bucket storage
  const cleanPath = proofPathOrUrl.replace(/^payment-proofs\//, '')
  const supabase = getSupabase()
  const { data, error } = await supabase.storage
    .from('payment-proofs')
    .createSignedUrl(cleanPath, 3600) // 1 jam

  if (error || !data?.signedUrl) {
    console.error('Gagal membuat signed URL bukti transfer:', error)
    return null
  }

  return data.signedUrl
}
