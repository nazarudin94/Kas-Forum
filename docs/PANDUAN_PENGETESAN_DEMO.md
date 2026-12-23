# Panduan Pengetesan Aplikasi KasKita (Demo / UAT)

Dokumen ini digunakan untuk menguji seluruh alur utama **KasKita** oleh internal maupun client di environment **Demo** tanpa memengaruhi data production.

---

## 1. Informasi Environment Demo

- **URL Demo:** `https://kas-forum-5gdw.vercel.app`
- **Database Demo:** Terpisah 100% dari production (`kas-blok`).
- **Aturan Keamanan:**
  - Gunakan **100% data dummy** (nama, nomor HP, bukti transfer, dan QRIS fiktif).
  - **Jangan** mengunggah foto KTP/KK atau nomor HP asli di link demo.
  - **Jangan** membagikan akun `ADMIN` kepada client.

### Akun Uji Coba (Placeholder)

| Peran | Username | Password | Catatan |
| :--- | :--- | :--- | :--- |
| Ketua | `demo_ketua` | *(isi dari pengelola demo)* | Monitoring, rekap tunggakan, log verifikasi |
| Bendahara | `demo_bendahara` | *(isi dari pengelola demo)* | Kas, tagihan, verifikasi, pengeluaran, Buku Kas |
| Sekretaris | `demo_sekretaris` | *(isi dari pengelola demo)* | Data rumah/warga, pengumuman, ronda |
| Warga | `demo_warga` | *(isi dari pengelola demo)* | Tagihan saya, pembayaran, pengumuman, ronda |

---

## 2. Skenario End-to-End Utama (Disarankan Dicoba Pertama)

1. **Sekretaris membuat rumah dummy** (Blok `F` No `01`, nama dummy) → pastikan kode klaim otomatis muncul.
2. **Bendahara membuat pos iuran aktif** (mis. *Iuran Bulanan* Rp50.000) → pastikan tagihan otomatis terbentuk untuk rumah aktif.
3. **Warga login → Tagihan saya** → pilih tagihan → unggah bukti transfer dummy → kirim.
4. **Bendahara → Verifikasi** → lihat notifikasi masuk di lonceng → **Setujui** pembayaran.
5. **Bendahara → Ringkasan & Buku Kas Umum** → pastikan saldo kas, grafik arus kas, dan saldo berjalan bertambah sesuai nominal.
6. **Sekretaris → Pengumuman** → buat pengumuman lengkap dengan tanggal/jam/lokasi → cek notifikasi muncul di akun Warga, Bendahara, dan Ketua.
7. **Sekretaris → Hapus pengumuman** yang tadi dibuat → pastikan notifikasi terkait ikut hilang di lonceng akun lain.

---

## 3. Checklist Pengetesan per Peran

### A. Login, Sesi, & Tampilan Umum
- [ ] Membuka halaman login pertama kali **tidak** menampilkan error `Auth session missing!`.
- [ ] Login berhasil untuk masing-masing peran (`demo_ketua`, `demo_bendahara`, `demo_sekretaris`, `demo_warga`).
- [ ] Checkbox **Ingat username di perangkat ini** menyimpan username setelah logout (password tidak disimpan di `localStorage`).
- [ ] Tautan Instagram **`@warga_buana2`** di footer halaman login & dashboard sejajar rapi dan membuka profil Instagram di tab baru.
- [ ] Tampilan responsif rapi di layar HP maupun desktop.
- [ ] Tombol **Logout** mengembalikan pengguna ke halaman login tanpa error.

### B. Peran Sekretaris (`demo_sekretaris`)
- [ ] Menu lengkap tampil (Ringkasan, Administrasi warga/Rekap rumah, Pengumuman, Jadwal ronda, Pengurus, Buku Kas Umum, Pengeluaran, Unduh).
- [ ] **Tambah rumah baru** (status *Dihuni Pemilik* / *Dikontrak* / *Kosong*) berjalan tanpa error RPC `save_house_record`.
- [ ] Edit data rumah (termasuk no. HP pemilik untuk status *Dikontrak*) tersimpan dengan benar.
- [ ] **Pengumuman:** buat, edit, sematkan (*pin*), lepas sematan, dan hapus pengumuman.
- [ ] Format **Waktu & Lokasi Pelaksanaan** (tanggal, jam, tempat) tampil rapi di kartu Ringkasan & halaman Pengumuman.
- [ ] **Jadwal Ronda:** tambah, ubah, dan hapus jadwal ronda.
- [ ] **Dokumen KTP/KK** (jika diuji dengan gambar dummy): verifikasi/tolak dokumen digital warga dan perbarui status berkas fisik.

### C. Peran Warga (`demo_warga`)
- [ ] **Ringkasan:** menampilkan saldo kas, total pemasukan, total pengeluaran, dan highlight pengumuman terbaru.
- [ ] **Tagihan saya:** menampilkan tagihan aktif & status (`UNPAID` / `PENDING` / `PAID`).
- [ ] Ajukan pembayaran transfer/QRIS (single atau multi-bulan) dengan foto dummy → status berubah menjadi `PENDING`.
- [ ] **Pengeluaran:** dapat melihat daftar pengeluaran transparan yang sudah disetujui.
- [ ] **Pengumuman & Jadwal Ronda:** hanya tampil sesuai data aktif (warga tidak melihat tombol tambah/edit/hapus).
- [ ] **Notifikasi In-App:** ikon lonceng menampilkan angka belum dibaca, klik item langsung membuka tab terkait, tombol **Tandai semua** bekerja.

### D. Peran Bendahara (`demo_bendahara`)
- [ ] **Pos & Tagihan:** buat/edit pos iuran rutin atau event.
- [ ] **Verifikasi:** setujui pembayaran warga (saldo bertambah) dan tolak pembayaran dengan alasan wajib (warga menerima notifikasi alasan penolakan).
- [ ] **Pemasukan (Pembayaran Tunai):**
  - [ ] Modal pembayaran tunai menampilkan tagihan jatuh tempo di atas dan accordion bayar di muka (s.d. 12 bulan).
  - [ ] Pilih 1 atau beberapa tagihan → total terhitung akurat → simpan.
- [ ] **Pengeluaran:**
  - [ ] Catat pengeluaran baru (dengan bukti/URL bila ada).
  - [ ] **Edit** & **Batalkan (Void)** pengeluaran salah input dengan alasan wajib → baris asli tetap tercatat sebagai `VOID` (tidak terhapus permanen) dan saldo ter-update.
- [ ] **Grafik Arus Kas & Rasio Ketertiban:** toggle 6/12 bulan berjalan dan menampilkan persentase rumah lunas bulan ini.
- [ ] **Buku Kas Umum:** filter rentang tanggal/bulan menampilkan mutasi kronologis uang masuk & keluar lengkap dengan saldo berjalan (*running balance*).
- [ ] **Unduh Laporan:** ekspor **CSV** dan **Cetak/Simpan PDF** berhasil sesuai filter periode.

### E. Peran Ketua (`demo_ketua`)
- [ ] **Ringkasan:** menampilkan grafik arus kas & rasio ketertiban iuran.
- [ ] **Rekap Rumah / Tunggakan:** daftar rumah, status hunian, jumlah tagihan tertunggak, dan nominal tunggakan akurat.
- [ ] **Log Verifikasi:** menampilkan riwayat persetujuan/penolakan pembayaran.
- [ ] **Buku Kas Umum, Pengumuman, & Jadwal Ronda:** dapat dilihat dengan rapi.

---

## 4. Checklist Notifikasi Push (Opsional — Jika Aktif)

### Web / PWA (`https://kas-forum.vercel.app`)
- [ ] **Android (Chrome) / iOS (Safari → Add to Home Screen):** tombol **Aktifkan notif HP** muncul di dalam popover lonceng.
- [ ] Setelah diizinkan dan aplikasi ditutup, pengumuman baru memunculkan notifikasi di layar kunci.
- [ ] Badge angka merah muncul pada ikon layar utama (iOS PWA) dan hilang setelah semua notifikasi ditandai dibaca.

### APK Android (`KasKita.apk` terbaru)
- [ ] Izin notifikasi (`POST_NOTIFICATIONS`) diminta saat menekan **Aktifkan notif HP**.
- [ ] Saat APK ditutup/di background, pengumuman baru memunculkan notifikasi sistem (`kaskita_notifications_v2`).
- [ ] Pada HP yang mengaktifkan *Lencana ikon aplikasi* (Angka), badge angka muncul di ikon aplikasi selama notifikasi masih ada di bilah atas.
- [ ] Setelah notifikasi dibuka/di-swipe dari bilah atas, badge ikon otomatis hilang (perilaku standar Android).

---

## 5. Pencatatan Hasil Uji / Bug

| No | Fitur / Halaman | Peran | Status (`OK` / `Gagal`) | Catatan / Pesan Error |
| :---: | :--- | :--- | :---: | :--- |
| 1 | | | | |
| 2 | | | | |
| 3 | | | | |
| 4 | | | | |
| 5 | | | | |
