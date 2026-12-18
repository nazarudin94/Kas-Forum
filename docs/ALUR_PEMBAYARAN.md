# Dokumentasi Alur Pembayaran — Warga & Bendahara (KasKita)

Dokumen ini menjelaskan alur bisnis dan teknis proses penagihan, pembayaran (termasuk multi-bulan & prabayar hingga 12 bulan ke depan), verifikasi, hingga serah-terima kas pada aplikasi **KasKita**.

---

## 1. Gambaran Umum

Sistem pembayaran KasKita dirancang agar **transparan dan akuntabel**:
- Setiap pengajuan transfer warga maupun pencatatan tunai oleh petugas tercatat dengan jejak audit (`submitted_by`, `verified_by`, `verified_at`, dan `reject_reason` bila ditolak).
- Warga dan Bendahara dapat melunasi **beberapa bulan sekaligus**, termasuk **prabayar hingga 12 bulan ke depan** untuk pos iuran rutin (`RECURRING`) dengan mekanisme *lazy-insert* (baris tagihan masa depan baru dibuat di tabel `bills` saat benar-benar dibayar/diajukan).
- Pemasukan yang diverifikasi atau dicatat oleh role selain **`BENDAHARA`** belum langsung masuk ke saldo kas resmi sampai **Bendahara utama mengonfirmasi serah-terima** (`treasury_received_at`).

Terdapat **3 jalur pembayaran/pemasukan**:
1. **Transfer / QRIS Mandiri oleh Warga** — Warga mengunggah foto bukti transfer di dashboard (multi-bulan/prabayar), lalu pengurus berizin memeriksa dan menyetujui/menolak.
2. **Pembayaran Tunai (Cash) ke Pengurus / Bendahara** — Warga membayar tunai langsung, lalu petugas mencatat pelunasan satu atau beberapa tagihan sekaligus (termasuk prabayar 12 bulan).
3. **Pemasukan Lain (Non-Tagihan)** — Bendahara mencatat donasi, sponsor, atau kas masuk di luar tagihan rumah.

---

## 2. Diagram Alur Utama (Warga ↔ Bendahara)

```mermaid
sequenceDiagram
    autonumber
    actor B as Bendahara Utama
    actor P as Pengurus Verifikator (Non-Bendahara)
    participant S as Sistem / Supabase
    actor W as Warga

    B->>S: Buat / Aktifkan Pos Keuangan (status = ACTIVE)
    W->>S: Buka "Tagihan saya" (sync_resident_bills & get /api/warga/payment-options)
    S-->>W: Tampilkan tagihan aktif + opsi prabayar s.d. 12 bulan

    alt Bayar via Transfer / QRIS (Mandiri oleh Warga)
        W->>W: Pilih 1+ tagihan / bulan prabayar & foto bukti transfer
        W->>W: Kompresi otomatis WebP client-side
        W->>S: Unggah ke Storage privat (payment-proofs)
        W->>S: Ajukan batch pembayaran (submit_resident_payment_batch)
        S->>S: Lazy-insert tagihan prabayar bila perlu, simpan payments (PENDING), & ubah bills (PENDING)
        S-->>B: Muncul di antrean "Menunggu verifikasi"

        B->>S: Buka foto bukti via Modal In-App (Signed URL 1 jam)
        alt Bukti Valid (Setujui oleh Bendahara Utama)
            B->>S: review_payment(approve)
            S->>S: payments.status = APPROVED, bills.status = PAID, treasury_received_at = now()
            S-->>B: Saldo kas resmi langsung bertambah
        else Bukti Valid (Setujui oleh Verifikator Lain)
            P->>S: review_payment(approve)
            S->>S: payments.status = APPROVED, bills.status = PAID, treasury_received_at = NULL
            S-->>B: Masuk antrean "Menunggu diterima Bendahara utama"
            B->>S: confirm_treasury_payment_receipt
            S->>S: Isi treasury_received_at = now() → saldo kas resmi bertambah
        else Bukti Tidak Valid (Tolak + Alasan Wajib)
            S->>S: payments.status = REJECTED (simpan reject_reason) & bills.status = UNPAID
            S-->>W: Tampilkan alasan penolakan; tagihan dapat diajukan ulang
        end
    else Bayar Tunai Langsung (Multi-bulan / Prabayar)
        W->>B: Serahkan uang tunai sesuai total tagihan terpilih
        B->>S: Pilih rumah + tagihan / bulan prabayar (record_cash_payment_batch)
        S->>S: Lazy-insert tagihan prabayar bila perlu, simpan payments (CASH, APPROVED), & ubah bills (PAID)
        S-->>W: Tagihan langsung berstatus "Lunas" & kwitansi tersedia
    end
```

---

## 3. Siklus Status (State Machine)

### 3.1 Status Tagihan (`bills.status`)

```mermaid
stateDiagram-v2
    [*] --> UNPAID: Pos ACTIVE & masuk periode berjalan (atau di-lazy-insert)
    UNPAID --> PENDING: Warga kirim bukti transfer
    PENDING --> PAID: Disetujui Verifikator / Bendahara
    PENDING --> UNPAID: Ditolak Verifikator / Bendahara
    UNPAID --> PAID: Dicatat Tunai (record_cash_payment_batch)
```

| Status DB | Label UI | Arti |
|---|---|---|
| `UNPAID` | **Belum lunas** | Tagihan sudah terbit dan siap dibayar/diajukan oleh Warga atau dicatat tunai. |
| `PENDING` | **Menunggu** | Warga sudah mengirim bukti transfer dan sedang menunggu pemeriksaan. Tagihan terkunci agar tidak diajukan ganda. |
| `PAID` | **Lunas** | Pembayaran sudah disetujui (atau dicatat tunai). |

### 3.2 Status Pembayaran (`payments.status` & `treasury_received_at`)

| Status DB | Serah-Terima (`treasury_received_at`) | Label UI | Pengaruh ke Saldo Kas Resmi |
|---|---|---|---|
| `PENDING` | `NULL` | **Menunggu** | **Belum dihitung** ke saldo kas resmi. |
| `APPROVED` | `NULL` | **Disetujui (Menunggu serah-terima)** | Tagihan warga sudah lunas, tetapi **belum menambah** total pemasukan/saldo resmi sampai Bendahara utama menandai diterima. |
| `APPROVED` | Terisi timestamp | **Disetujui (Diterima Bendahara utama)** | **Menambah** total pemasukan (`totalCash` / `totalTransfer`) & saldo kas resmi pos terkait. |
| `REJECTED` | `NULL` | **Ditolak** | **Tidak dihitung** ke saldo kas; tersimpan di riwayat beserta alasan penolakan. |

---

## 4. Penjelasan Tahap demi Tahap

### Tahap 1 — Pengaturan Pos & Terbitnya Tagihan
- **Halaman:** `/dashboard/bendahara` → tab **Pos & tagihan** → tombol **Buat pos**.
- **Aturan Penerbitan Tagihan:**
  - Halaman daftar tagihan Warga menampilkan tagihan sampai bulan berjalan berdasarkan waktu **Asia/Jakarta (WIB)**, sedangkan opsi pembayaran turut menyediakan prabayar hingga 12 bulan ke depan untuk pos rutin (`RECURRING`).
  - Bendahara mengisi nama pos, jenis (`Iuran rutin` / `Kas kegiatan`), nominal per rumah, rentang `Bulan mulai` – `Bulan selesai`, `Tanggal jatuh tempo bulanan (1–28)`, dan **Status pos** (`Aktif` / `Nonaktif`).
  - **Jika Status = `Aktif` (`ACTIVE`):**
    - Pos tampil pada ringkasan kas serta menghasilkan tagihan bulanan (atau kegiatan) bagi seluruh rumah aktif (`houses.is_active = true`).
    - Saat bulan berganti, `sync_resident_bills` dan `get_unpaid_bills_for_cash` menyinkronkan tagihan hingga bulan berjalan secara otomatis tanpa menumpuk tagihan masa depan sebelum waktunya.
    - Saat ada rumah/warga baru ditambahkan (`save_house_record`), rumah tersebut langsung dibuatkan tagihan bulan berjalan untuk pos rutin aktif.
  - **Jika Status = `Nonaktif` (`CLOSED`):**
    - Pos **tidak ditampilkan** di halaman pembayaran Warga dan tidak menerbitkan tagihan baru.

---

### Tahap 2 — Pembayaran oleh Warga (QRIS/Transfer atau Tunai)
- **Halaman:** `/dashboard/warga` → tab **Ringkasan** atau **Tagihan saya**.
- **Langkah Warga:**
  1. Melihat daftar tagihan rumah miliknya sendiri pada kartu **Tagihan rumah** beserta status batas bayar.
  2. Memilih metode pembayaran:
     - **Tunai:** serahkan nominal sesuai tagihan ke pengurus/Bendahara agar dicatat di sistem.
     - **QRIS / Transfer:** pindai atau unduh gambar QRIS di halaman warga, transfer sesuai total tagihan yang dipilih, lalu buka modal **Ajukan pembayaran**.
  3. Di modal **Ajukan pembayaran** (`GET /api/warga/payment-options`):
     - Dapat mencentang **satu atau beberapa tagihan sekaligus** (tertunggak/berjalan maupun opsi **prabayar hingga 12 bulan ke depan** di dalam accordion).
     - **Total nominal** dihitung otomatis dari jumlah tagihan terpilih (bersifat *read-only* untuk mencegah selisih nominal).
     - **Mengunggah foto / tangkapan layar bukti transfer** (JPG, PNG, atau WebP). Gambar otomatis dikompresi menjadi WebP hemat kuota di perangkat pengguna (`uploadPaymentProof`) lalu diunggah ke bucket privat Supabase Storage `payment-proofs`.
     - Mengisi **Catatan** tambahan bila perlu (`notes`, opsional, maks. 255 karakter).
  4. Klik **Kirim pengajuan**.
- **Proses di Sistem (`POST /api/warga/payments` → RPC `submit_resident_payment_batch`):**
  - Memastikan akun warga memiliki permission `bills:create` dan tagihan milik `current_warga_house_id()`.
  - Memvalidasi hingga maks. 120 tagihan per pengajuan (termasuk memeriksa keabsahan periode & nominal setiap item `futureBills` dengan pengecekan ulang pada kondisi konflik/race).
  - Mengunci baris tagihan (`FOR UPDATE`), memastikan status `UNPAID`, me-lazy-insert baris `bills` bagi bulan prabayar yang belum ada, membuat baris `payments` (`TRANSFER`, `PENDING`), serta mengubah `bills.status` menjadi `PENDING`.

---

### Tahap 3 — Pemeriksaan & Verifikasi oleh Bendahara / Pengurus Berizin
- **Halaman:** `/dashboard/bendahara` → tab **Ringkasan** (tampilan ringkas) atau tab **Verifikasi** (daftar lengkap).
- **Data yang Diperiksa (`GET /api/bendahara/payments/pending`):**
  - Kode rumah (`houseCode`), nama warga pengaju (`submittedBy`), nama pos, nominal, dan catatan warga.
  - Tombol **Lihat foto bukti pembayaran** membuka **Modal Dialog In-App** dengan **Signed URL privat (berlaku 1 jam)** dari bucket `payment-proofs` (aman di WebView Android APK; tautan eksternal tetap divalidasi lewat `safeProofUrl`).
- **Keputusan Verifikator (`POST /api/bendahara/payments/:id/approve|reject` → RPC `review_payment`):**
  1. **Jika Klik `Setujui` (`approve`):**
     - `payments.status` diubah menjadi `APPROVED`, mencatat `verified_by` dan `verified_at = now()`.
     - Jika verifikator memiliki role **`BENDAHARA`**, `treasury_received_at` & `treasury_received_by` otomatis terisi sehingga langsung menambah saldo kas resmi.
     - Jika verifikator memiliki role lain, `treasury_received_at` dibiarkan `NULL` dan transaksi masuk daftar tunggu serah-terima Bendahara utama.
     - `bills.status` diubah menjadi `PAID` dan `paid_at = now()`, sehingga warga langsung dapat mencetak/menyimpan kwitansi PDF di **Riwayat pembayaran**.
  2. **Jika Klik `Tolak` (`reject`):**
     - Verifikator **wajib** mengisi kolom **Alasan penolakan** (validasi UI & database).
     - `payments.status` diubah menjadi `REJECTED` beserta `reject_reason`, sedangkan `bills.status` dikembalikan ke **`UNPAID`** agar warga dapat mengajukan ulang dengan bukti yang benar.

---

### Tahap 4 — Pembayaran Tunai, Serah-Terima Kas, & Pemasukan Lain
- **Halaman:** `/dashboard/bendahara` → tab **Pemasukan**.

1. **Konfirmasi Serah-Terima Bendahara Utama (`GET /api/bendahara/payments/awaiting-treasury` + `POST /api/bendahara/payments/:id/receive`):**
   - Khusus tampil untuk role `BENDAHARA` apabila ada pembayaran yang disetujui/dicatat oleh petugas selain `BENDAHARA`.
   - Klik **Tandai diterima** memanggil RPC `confirm_treasury_payment_receipt`, mengisi `treasury_received_at` & `treasury_received_by`, dan langsung memperbarui total kas resmi (`totalIncome`, `totalCash`, `totalTransfer`).

2. **Pembayaran Tunai Tagihan (`GET /api/bendahara/bills/unpaid` + `POST /api/bendahara/payments/cash`):**
   - `get_unpaid_bills_for_cash` menyinkronkan tagihan s.d. bulan berjalan ke tabel `bills` dan menampilkan prabayar 12 bulan ke depan sebagai opsi virtual (`billId = null`, tanpa mengisi tabel `bills` lebih awal).
   - **Tampilan modal Pembayaran Tunai:**
     - Pencarian & filter blok rumah (otomatis reset saat modal dibuka/ditutup).
     - Dropdown **Pilih rumah** menampilkan rincian jumlah tagihan jatuh tempo vs prabayar (contoh: `F-01 · Budi (1 belum lunas · 12 prabayar)`).
     - Daftar tagihan dikelompokkan per pos dengan **tagihan jatuh tempo/berjalan di bagian atas** (urut terlama → terbaru), tombol cepat **Pilih semua belum lunas** / **Reset pilihan**, serta opsi **Prabayar** di accordion terpisah.
     - Footer *sticky* di bagian bawah modal menampilkan total diterima dan tombol **Catat Tunai · Rp...**.
   - Saat disimpan, RPC `record_cash_payment_batch` memproses tagihan existing (`requested_bill_ids`) sekaligus melakukan **lazy-insert** untuk bulan prabayar terpilih (`requested_future_bills`), memverifikasi total nominal seluruh item (`expected_amount = requested_amount`), mencatat `payments` (`CASH`, `APPROVED`), dan melunasi `bills` (`PAID`).

3. **Catat Pemasukan Lain (`POST /api/bendahara/income` → RPC `record_other_income`):**
   - Digunakan untuk kas masuk non-tagihan (donasi sukarela, sponsor kegiatan) melalui modal **Catat pemasukan**.
   - Hanya dapat dicatat ke pos keuangan berstatus **`ACTIVE`** dan otomatis mencatat `treasury_received_at` bila diinput oleh role `BENDAHARA`.

4. **Laporan & Bukti Pengeluaran Bendahara:**
   - Pada tab **Pengeluaran** (`BendaharaExpensePanel`), nota pengeluaran diunggah langsung sebagai gambar (otomatis dikompresi WebP ke `payment-proofs`) dan dilihat melalui modal pratinjau in-app.
   - Daftar iuran bulanan sudah dibayar dapat diekspor ke PDF maupun CSV bagi pengguna dengan permission RBAC `'export'`.

---

## 5. Kontrol Keamanan & Integritas Data

| Aspek | Mekanisme Pengamanan |
|---|---|
| **Isolasi Data Warga (RLS)** | Warga hanya bisa membaca `bills` dan `payments` milik rumahnya (`house_id = current_warga_house_id()`). |
| **Pencegahan Double Submit & Race Condition** | RPC batch pembayaran (`submit_resident_payment_batch` & `record_cash_payment_batch`) mengunci baris tagihan secara terurut (`FOR UPDATE`) serta memvalidasi status & `amount_due` termasuk pada branch `on conflict`. |
| **Prabayar Lazy-Insert** | Tagihan 12 bulan ke depan tidak dimaterialisasi sebelum dibayar, sehingga perubahan tarif `amount_per_house` atau penonaktifan rumah sebelum bulan berikutnya tetap akurat. |
| **Pemisahan Verifikasi vs Kas Resmi** | Persetujuan oleh non-`BENDAHARA` melunasi tagihan warga tetapi menahan pengakuan saldo kas resmi hingga serah-terima dikonfirmasi oleh Bendahara utama. |
| **Kesesuaian Nominal & Batas Batch** | Database memeriksa kecocokan total nominal dan membatasi maks. 120 tagihan per transaksi. |
| **Keamanan File & Ekspor** | Bukti transfer dan nota disimpan di bucket privat `payment-proofs` (Signed URL 1 jam); tautan eksternal disaring `safeProofUrl`; ekspor CSV mensterilkan awalan formula (`=`, `+`, `-`, `@`, tab, CR). |
| **Perlindungan Riwayat Transaksi** | Pos keuangan yang sudah memiliki transaksi di `payments` atau `expenses` tidak dapat dihapus (`delete_fund` mengarahkan untuk mengubah status pos menjadi **Nonaktif**). |

---

## 6. Referensi File Terkait

- **UI Komponen & Form:** `FE/src/pages/dashboard/WorkspacePanels.tsx`
  - `WargaBillsPanel` — daftar tagihan warga, QRIS, form modal multi-bulan/prabayar, & riwayat + kwitansi.
  - `PaymentReviewPanel` & `PaymentReviewCard` — antrean verifikasi + modal pratinjau foto bukti.
  - `FundsPanel` — CRUD pos keuangan & pengaturan jadwal/status aktif.
  - `IncomePanel` — konfirmasi serah-terima kas utama, modal pembayaran tunai multi-bulan/prabayar, modal pemasukan lain, & riwayat iuran bulanan.
  - `BendaharaExpensePanel` — catat pengeluaran dengan upload foto nota WebP & modal pratinjau nota.
- **Ringkasan Kas:** `FE/src/pages/DashboardPage.tsx` (`SummaryCards`, `FundHighlights`)
- **Pemetaan Endpoint ke Supabase:** `FE/src/lib/api.ts`
- **Kompresi & Storage:** `FE/src/lib/storage.ts` (`uploadPaymentProof`, `getProofSignedUrl`)
- **Ekspor PDF / CSV:** `FE/src/lib/export.ts` (`downloadCsv`, `printHtmlDocument`, `printPaymentReceipt`, `canExportDocuments`)
- **Fungsi RPC & Skema Supabase:** `FE/supabase/migrations/` (`get_public_finance_summary`, `sync_resident_bills`, `submit_resident_payment_batch`, `review_payment`, `confirm_treasury_payment_receipt`, `get_unpaid_bills_for_cash`, `record_cash_payment_batch`, `record_other_income`, `create_fund`, `update_fund`)
