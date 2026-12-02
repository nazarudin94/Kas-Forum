import { Capacitor, registerPlugin } from '@capacitor/core'

interface KasKitaDownloadPlugin {
  downloadFile(options: { url: string; filename: string }): Promise<{ downloadId: number }>
}

const KasKitaDownload = registerPlugin<KasKitaDownloadPlugin>('KasKitaDownload')

export async function downloadFile(url: string, filename: string): Promise<void> {
  if (Capacitor.isNativePlatform()) {
    try {
      await KasKitaDownload.downloadFile({ url, filename })
    } catch (reason) {
      const detail = reason instanceof Error ? reason.message : 'Plugin unduhan tidak tersedia.'
      throw new Error(`Gagal mengunduh QRIS. Pastikan APK terbaru sudah terpasang. ${detail}`)
    }
    return
  }

  const link = document.createElement('a')
  link.href = url
  link.download = filename
  link.style.display = 'none'
  document.body.appendChild(link)
  link.click()
  link.remove()
}
