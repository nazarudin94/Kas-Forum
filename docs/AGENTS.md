# AGENTS.md — KasKita Frontend

> Baca file ini di awal setiap sesi AI baru. Berisi ringkasan arsitektur, konvensi kode, dan panduan kontribusi proyek ini.

---

## 1. Gambaran Proyek

**KasKita** adalah aplikasi manajemen keuangan kas blok/lingkungan berbasis web (dan opsional build APK Android lokal via Capacitor).
Frontend ini dibangun dengan **React 19 + Vite 8 + TypeScript 7 + Tailwind CSS 4** dan terhubung langsung ke **Supabase** (tanpa backend server terpisah).

- **Nama aplikasi**: KasKita (`v1`)
- **Lokasi FE & root Git**: `d:/PRIBADI/Learning/KeunganForum/FE/`
- **Backend**: Supabase (Auth, PostgreSQL, Storage bucket privat, Edge Functions, RPC)
- **Deploy Web**: Vercel (`https://kas-forum.vercel.app`, SPA rewrite via `vercel.json`)
- **Mobile (lokal)**: Capacitor Android (`FE/android/`, diabaikan oleh `.gitignore` dan `.vercelignore`)
- **Linter**: oxlint

---

## 2. Struktur Folder

```text
FE/
├── public/                   # Aset statis (favicon, icon SVG, QRIS)
├── src/
│   ├── App.tsx               # Root app: routing, ProtectedRoute, ChangePasswordRoute, backButton Android
│   ├── App.css               # Stylesheet utama komponen, layout dashboard, modal, & responsive
│   ├── main.tsx              # Entry point React
│   ├── index.css             # Import Tailwind CSS & base layer
│   ├── types.ts              # Semua TypeScript types/interfaces global
│   │
│   ├── auth/
│   │   ├── AuthContext.ts    # React Context + hook useAuth()
│   │   └── AuthProvider.tsx  # Implementasi AuthProvider (loadUser, signIn, signOut, changePassword)
│   │
│   ├── components/
│   │   └── UI.tsx            # Komponen UI reusable: Button, Card, Notice, StatusBadge, SectionTitle, EmptyState, LoadingState, MoneyInput
│   │
│   ├── hooks/
│   │   └── useResource.ts    # Hook generik untuk fetch data via api()
│   │
│   ├── lib/
│   │   ├── api.ts            # Lapisan "API" — query, RPC, & Edge Function Supabase dipetakan dari path REST-like
│   │   ├── download.ts       # Helper unduh file (native KasKitaDownload plugin / browser)
│   │   ├── export.ts         # Ekspor CSV (proteksi formula injection) & pratinjau cetak/PDF A4 in-app
│   │   ├── format.ts         # formatCurrency (IDR aman desimal), formatNominalInput, formatDate (id-ID), safeProofUrl
│   │   ├── roles.ts          # dashboardPathForRole(role) → redirect path per peran
│   │   ├── storage.ts        # Kompresi WebP, upload/signed URL payment-proofs & resident-documents
│   │   └── supabase.ts       # getSupabase() singleton (schema tetap public), usernameToAuthEmail()
│   │
│   └── pages/
│       ├── LoginPage.tsx         # Halaman masuk & tab Aktivasi Warga (klaim rumah)
│       ├── ChangePasswordPage.tsx# Ganti password wajib saat mustChangePassword === true
│       ├── DashboardPage.tsx     # Dashboard utama: sidebar nav, tab switching, ringkasan kas
│       └── dashboard/
│           ├── WorkspacePanels.tsx   # Panel operasional Warga, Bendahara, Sekretaris, Ketua, & Jadwal Ronda
│           ├── PengurusPanel.tsx     # Direktori & CRUD data pengurus blok
│           └── RbacManagementPanel.tsx # Manajemen RBAC: users, role-menu matrix (khusus ADMIN)
│
├── supabase/
│   ├── config.toml           # Konfigurasi Supabase CLI lokal (project_id = "kaskita")
│   ├── seed.sql              # Seed role, menu, dan permission bawaan
│   ├── migrations/           # Sumber resmi perubahan schema PostgreSQL (timestamped)
│   └── functions/            # Deno Edge Functions
│
├── docs/
│   ├── AGENTS.md                 # ← file ini
│   ├── ALUR_PEMBAYARAN.md        # Dokumentasi alur tagihan, pembayaran, prabayar, & verifikasi
│   ├── supabase-workflow.md      # Panduan migrasi database & status sinkronisasi
│   └── MITIGASI_DAN_RECOVERY.md  # Panduan backup SQL, uji restore, & mitigasi insiden
├── .env.example              # Template env vars
├── .env.local                # Env lokal (tidak di-commit)
├── vite.config.ts            # Plugin: @vitejs/plugin-react, @tailwindcss/vite
├── vercel.json               # Security headers (CSP, HSTS) & SPA rewrite: semua route → index.html
└── package.json
```

*(Folder `android/`, `scripts/`, `assets/`, `capacitor.config.ts`, dan `*.apk` hanya digunakan lokal untuk membangun APK Android serta dikecualikan di `.gitignore` dan `.vercelignore`.)*

---

## 3. Cara Jalankan

```bash
# Install dependencies
npm install

# Dev server
npm run dev

# Build produksi
npm run build

# Lint
npm run lint

# Build APK Android lokal (opsional, dari Windows PowerShell)
npm run cap:icons
npm run cap:sync
npm run cap:apk
```

**Environment variables** (isi di `.env.local`):
```env
VITE_SUPABASE_URL=https://your-project.supabase.co
VITE_SUPABASE_ANON_KEY=your-supabase-anon-key
```

Frontend selalu memakai schema `public`, baik untuk Supabase lokal maupun hosted. Jangan menambahkan atau menggunakan `VITE_SUPABASE_SCHEMA`.

---

## 4. Arsitektur & Pola Kode

### 4.1 Autentikasi

- Supabase Auth digunakan dengan email internal buatan: `usernameToAuthEmail(username)` → `username@auth.kaskita.invalid`.
- `AuthProvider` mendengarkan `onAuthStateChange` dan memuat profil user dari tabel `users`, role dari `roles`, serta menu dari `role_menus`.
- Setelah login, jika `mustChangePassword === true`, pengguna wajib diarahkan ke `/change-password` (`ChangePasswordPage`) sebelum dapat mengakses dashboard; `changePassword()` memperbarui sandi, memanggil RPC `mark_password_changed`, lalu me-refresh profil via `refreshUser()`.
- Fitur *Ingat username* (`kaskita_saved_username_v1` di `localStorage`) **hanya menyimpan username** — password tidak pernah disimpan di `localStorage` (data legacy `kaskita_saved_login_v1` otomatis dibersihkan saat startup, logout, maupun ganti password).
- Warga baru dapat mengaktifkan akun sendiri melalui tab **Aktivasi Warga** di `LoginPage` memakai kode klaim 6 karakter lewat Edge Function `claim-warga-account`.
- Context tersedia via hook `useAuth()` → `{ user, loading, startupError, signIn, signOut, refreshUser, changePassword }`.

### 4.2 Routing

```text
/                     → LoginPage (jika belum login) atau redirect ke dashboard sesuai role
/change-password      → ChangePasswordRoute (wajib saat user.mustChangePassword === true)
/dashboard/warga      → ProtectedRoute role="WARGA"
/dashboard/bendahara  → ProtectedRoute role="BENDAHARA"
/dashboard/ketua      → ProtectedRoute role="KETUA"
/dashboard/sekretaris → ProtectedRoute role="SEKRETARIS"
/dashboard/admin      → ProtectedRoute role="ADMIN"
/dashboard/custom     → ProtectedRoute untuk role custom (RBAC dinamis)
```

### 4.3 Layer API (`src/lib/api.ts`)

Tidak ada backend Express/Node. Semua request diimplementasikan langsung ke Supabase di dalam fungsi `api(path, options)`. Pola path mirip REST API konvensional:

| Path | Method | Implementasi Supabase |
|---|---|---|
| `/api/public/summary` | GET | RPC `get_public_finance_summary` (`totalCash` & `totalTransfer` wajib tersedia) |
| `/api/public/expenses` | GET | View `v_public_expenses` (fallback tabel `expenses`) |
| `/api/public/claimable-houses` | GET | RPC `get_claimable_houses` |
| `/api/public/claim-house` | POST | Edge Function `claim-warga-account` |
| `/api/pengurus/members` | GET/POST | Tabel `pengurus_members` |
| `/api/pengurus/members/:id` | PUT/DELETE | Tabel `pengurus_members` |
| `/api/warga/bills` | GET | RPC `sync_resident_bills` + tabel `bills` |
| `/api/warga/payment-options` | GET | RPC `sync_resident_bills` + tagihan berjalan & opsi prabayar 12 bulan |
| `/api/warga/profile` | GET/PUT | RPC `get_warga_profile` / `update_warga_profile` |
| `/api/warga/documents` | GET | Tabel `resident_documents` |
| `/api/warga/payments` | GET/POST | Tabel `payments` / RPC `submit_resident_payment_batch` |
| `/api/bendahara/payments/pending` | GET | Tabel `payments` (`status = 'PENDING'`) |
| `/api/bendahara/payments/awaiting-treasury` | GET | Tabel `payments` (`status = 'APPROVED'`, `treasury_received_at is null`) |
| `/api/bendahara/payments/approved-monthly` | GET | Tabel `payments` (iuran rutin disetujui) |
| `/api/bendahara/payments/:id/approve\|reject` | POST | RPC `review_payment` |
| `/api/bendahara/payments/:id/receive` | POST | RPC `confirm_treasury_payment_receipt` |
| `/api/bendahara/funds` | GET/POST | Tabel `finance_funds` / RPC `create_fund` |
| `/api/bendahara/funds/:id` | PUT/DELETE | RPC `update_fund` / `delete_fund` |
| `/api/bendahara/bills/generate` | POST | RPC `generate_bills` |
| `/api/bendahara/expenses` | GET/POST | Tabel `expenses` / RPC `create_expense` |
| `/api/bendahara/income` | POST | RPC `record_other_income` |
| `/api/bendahara/bills/unpaid` | GET | RPC `get_unpaid_bills_for_cash` (tagihan berjalan + prabayar virtual 12 bulan) |
| `/api/bendahara/payments/cash` | POST | RPC `record_cash_payment_batch` (mendukung multi-tagihan + `futureBills` lazy-insert) |
| `/api/ketua/houses/arrears` | GET | View `v_house_arrears` + status dokumen `warga` |
| `/api/ketua/expenses` | GET | View `v_public_expenses` |
| `/api/ketua/verification-log` | GET | View `v_verification_log` |
| `/api/sekretaris/houses` | POST | RPC `save_house_record` |
| `/api/sekretaris/houses/:id/active` | POST | RPC `set_house_active` |
| `/api/sekretaris/houses/:id/claim-code` | POST | RPC `regenerate_house_claim_code` |
| `/api/sekretaris/houses/:id/tenants` | GET/POST | Edge Function `tenant-user-management` |
| `/api/sekretaris/houses/:id/documents` | GET | RPC `get_house_resident_document_status` |
| `/api/sekretaris/resident-documents/pending-count\|pending` | GET | Tabel `resident_documents` (`DIGITAL`, `PENDING`) |
| `/api/sekretaris/resident-documents/physical` | POST | RPC `submit_resident_document_physical` |
| `/api/sekretaris/resident-documents/:id/review` | POST | RPC `review_resident_document` |
| `/api/sekretaris/warga/delete` | POST | RPC `delete_warga_record` |
| `/api/sekretaris\|bendahara/users/:id/reset-password` & `/api/sekretaris/warga/:id/reset-password` | POST | Edge Function `reset-warga-password` |
| `/api/ronda/schedules` | GET/POST | View `v_ronda_schedules` / RPC `save_ronda_entry` |
| `/api/ronda/schedules/:id` | DELETE | RPC `delete_ronda_entry` |

> **Penting**: Jika menambah fitur baru, tambahkan handler baru di `api.ts` dengan pola yang sama. Jangan memanggil `getSupabase()` langsung dari komponen dashboard (kecuali `RbacManagementPanel.tsx` untuk pengelolaan matrix/role RBAC admin).

### 4.4 Hook `useResource<T>`

```ts
const { data, loading, error, reload } = useResource<Bill[]>('/api/warga/bills')
```

- Otomatis fetch saat mount dan saat `path` berubah
- `reload()` untuk refresh manual setelah mutasi

### 4.5 Peran (Role)

| Role key | Halaman | Fitur utama |
|---|---|---|
| `WARGA` | `/dashboard/warga` | Lihat tagihan & prabayar, ajukan pembayaran QRIS/transfer, profil & dokumen KTP/KK, jadwal ronda |
| `BENDAHARA` | `/dashboard/bendahara` | Verifikasi pembayaran, serah-terima kas utama, kelola pos, catat pengeluaran/pemasukan & pembayaran tunai |
| `KETUA` | `/dashboard/ketua` | Pantau rekap rumah, pengeluaran, jadwal ronda, & log verifikasi |
| `SEKRETARIS` | `/dashboard/sekretaris` | Administrasi rumah/warga, verifikasi dokumen KTP/KK, akun penyewa, reset password warga, & jadwal ronda |
| `ADMIN` | `/dashboard/admin` | Manajemen RBAC: akun pengguna & Role Menu matrix |
| Custom | `/dashboard/custom` | Akses sesuai menu yang diatur ADMIN |

### 4.6 RBAC Dinamis

- Tabel `roles`, `menus`, `role_menus` menentukan menu dan permission (`view`, `create`, `update`, `delete`) per role, termasuk permission khusus `'export'` (Unduh PDF & CSV) dan `'user_password_reset'`.
- ADMIN dapat membuat role baru via RPC `create_rbac_role` dan mengatur permission via RPC `save_role_menu_matrix`.
- Edge Function `admin-user-management` memeriksa permission menu `rbac` sesuai aksi (`create` → `create`, `delete` → `delete`, `update`/`reset-password`/`set-active` → `update`).

---

## 5. Konvensi Kode

- **TypeScript strict** — semua type ada di `src/types.ts`. Jangan gunakan `any` (misalnya `api.ts` menggunakan `Row = Record<string, unknown>` dan helper konversi bertipe ketat).
- **Penamaan**: camelCase untuk variabel/fungsi, PascalCase untuk komponen dan tipe.
- **CSS**: Style utama di `src/App.css`, import Tailwind di `src/index.css`. Utamakan class CSS terstruktur dibanding inline style panjang.
- **Error handling**: Semua async selalu dibungkus `try/catch`, tampilkan ke pengguna via komponen `<Notice>`.
- **Ekspor & Keamanan URL**: Sel CSV harus melalui sanitasi formula injection (`downloadCsv` di `src/lib/export.ts`), judul cetak di-escape via `escapeHtml`, dan tautan bukti eksternal divalidasi dengan `safeProofUrl()`.
- **Linter**: oxlint (bukan ESLint). Jalankan `npm run lint` dan `npm run build` sebelum commit.
- **Komentar & UI Text**: Bahasa Indonesia (sesuai domain RT/blok).

---

## 6. Supabase: Objek Database Penting

### Tabel
| Schema & Tabel | Keterangan |
|---|---|
| `public.users` | Profil pengguna (linked ke `auth.users`, mendukung `STAFF`, `OWNER`, `TENANT`) |
| `public.roles` | Daftar role (`WARGA`, `BENDAHARA`, `KETUA`, `SEKRETARIS`, `ADMIN`, custom) |
| `public.menus` | Daftar menu/fitur & izin khusus (`export`, `user_password_reset`) |
| `public.role_menus` | Matrix permission `role × menu` |
| `public.warga` | Data kepala warga & status verifikasi KTP/KK |
| `public.warga_pii` | Nomor HP/WhatsApp terenkripsi AES-256 + nomor tersamar (`081****1928`) |
| `app_private.pii_keys` | Kunci AES-256 untuk dekripsi nomor HP (terisolasi penuh dari API client) |
| `public.houses` | Data unit rumah (`house_code`, `block_code`, `occupancy_status`, `owner_phone`, `is_active`) |
| `public.house_claim_codes` | Kode klaim aktivasi rumah sekali pakai & pembatasan percobaan gagal |
| `public.resident_documents` | Metadata unggahan KTP/KK (digital/fisik) & retensi penghapusan |
| `public.finance_funds` | Pos keuangan (`RECURRING` / `EVENT`, jadwal tanggal jatuh tempo) |
| `public.bills` | Tagihan per rumah per periode |
| `public.payments` | Riwayat pembayaran (`PENDING` / `APPROVED` / `REJECTED`) & pelacakan `treasury_received_at` |
| `public.expenses` | Pengeluaran kas & path bukti nota |
| `public.ronda_schedules` | Pembagian regu ronda per malam (`SENIN`..`MINGGU`) |
| `public.pengurus_members` | Direktori kontak pengurus lingkungan |

### View
| View | Keterangan |
|---|---|
| `v_public_expenses` | Pengeluaran disetujui yang dapat dilihat publik/warga |
| `v_house_arrears` | Rekap tunggakan, status akun, & kontak per rumah |
| `v_verification_log` | Log verifikasi pembayaran oleh pengurus |
| `v_ronda_schedules` | Daftar jadwal ronda lengkap dengan info rumah & kontak |
| `v_fund_summary` | Ringkasan pemasukan diterima Bendahara utama, pengeluaran, & saldo per pos |

### RPC Utama (Stored Procedures)
| RPC | Dipanggil dari / Fungsi |
|---|---|
| `get_public_finance_summary` | `/api/public/summary` |
| `sync_resident_bills` | `/api/warga/bills` & `/api/warga/payment-options` |
| `submit_resident_payment_batch` | `/api/warga/payments` POST (multi-bulan & prabayar lazy-insert) |
| `review_payment` | `/api/bendahara/payments/:id/approve\|reject` |
| `confirm_treasury_payment_receipt` | `/api/bendahara/payments/:id/receive` |
| `create_fund` / `update_fund` / `delete_fund` | CRUD pos keuangan |
| `generate_bills` | `/api/bendahara/bills/generate` |
| `create_expense` | `/api/bendahara/expenses` POST |
| `record_other_income` | `/api/bendahara/income` POST |
| `get_unpaid_bills_for_cash` | `/api/bendahara/bills/unpaid` (sync s.d. bulan berjalan + prabayar virtual 12 bulan) |
| `record_cash_payment_batch` | `/api/bendahara/payments/cash` POST (multi-tagihan + prabayar lazy-insert) |
| `get_warga_profile` / `update_warga_profile` | `/api/warga/profile` (nomor disamarkan untuk `WARGA`) |
| `save_resident_document` / `review_resident_document` / `submit_resident_document_physical` / `get_house_resident_document_status` | Pengelolaan berkas KTP/KK |
| `get_claimable_houses` / `save_house_record` / `set_house_active` / `regenerate_house_claim_code` / `delete_warga_record` | Pengelolaan rumah & warga |
| `save_ronda_entry` / `delete_ronda_entry` | Pengelolaan jadwal ronda |
| `mark_password_changed` | `AuthProvider.changePassword()` |
| `save_role_menu_matrix` / `create_rbac_role` | `RbacManagementPanel` |
| `normalize_auth_user_tokens` / `auth_user_tokens_are_normalized` | Normalisasi token `auth.users` agar GoTrue tidak gagal scan `NULL` |

### Edge Functions
| Function | Keterangan |
|---|---|
| `admin-user-management` | CRUD, aktivasi, penghapusan, & reset password akun staf/pemilik (`ADMIN`) |
| `claim-warga-account` | Aktivasi mandiri akun warga dengan kode klaim (`house_claim_codes`) |
| `reset-warga-password` | Reset password sementara akun `WARGA` (`OWNER`/`TENANT`) |
| `tenant-user-management` | Daftar, pembuatan, & aktivasi akun penyewa (`SEKRETARIS`/`ADMIN`) |
| `resident-document-cleanup` | Pembersihan terjadwal dokumen warga nonaktif lewat `x-cleanup-secret` |

### Storage Buckets (Privat)
- `payment-proofs`: bukti transfer warga & bukti nota pengeluaran bendahara (diakses via Signed URL 1 jam).
- `resident-documents`: dokumen KTP/KK warga (WebP maks 300 KB, diakses via Signed URL 5 menit).

---

## 7. Hal yang Perlu Diperhatikan

- **Jangan** commit `.env.local`, `supabase/functions/.env`, maupun file backup `.sql` ke Git.
- **Jangan** memanggil `getSupabase()` langsung dari `WorkspacePanels.tsx` — gunakan `api()`. (Hanya `RbacManagementPanel.tsx` dan layer `lib/`/`auth/` yang memanggil `getSupabase()`.)
- **Privasi PII**: Kunci AES-256 disimpan di `app_private.pii_keys` (terpisah dari `public.warga_pii`). Backup database wajib menyertakan schema & data `app_private` serta `auth` (lihat [MITIGASI_DAN_RECOVERY.md](./MITIGASI_DAN_RECOVERY.md)).
- **Username** dikonversi ke email internal sebelum ke Supabase Auth: `username → username@auth.kaskita.invalid`.
- **Money values** selalu gunakan `formatCurrency()` dari `src/lib/format.ts` (aman untuk `bigint`, `number`, maupun `string`).
- **Proof URL**: selalu validasi tautan eksternal dengan `safeProofUrl()` sebelum digunakan (sudah diterapkan di `getProofSignedUrl()`).
- Routing SPA: semua path di-redirect ke `index.html` via `vercel.json`. Jangan tambahkan backend route di sini.

---

## 8. Alur Kerja Umum

```mermaid
flowchart TD
    A[Login] --> B{mustChangePassword?}
    B -- Ya --> C[ChangePasswordPage]
    C --> D[Dashboard]
    B -- Tidak --> D
    D --> E{Role?}
    E -- WARGA --> F[Tagihan, Prabayar, Profil & Ronda]
    E -- BENDAHARA --> G[Verifikasi, Serah-Terima, Pos, Tunai, Pengeluaran & Pemasukan]
    E -- SEKRETARIS --> H[Administrasi Rumah/Warga, Dokumen KTP/KK & Ronda]
    E -- KETUA --> I[Rekap Rumah, Pengeluaran, Ronda & Log Verifikasi]
    E -- ADMIN --> J[Manajemen RBAC & Role Menu]
    E -- Custom --> K[Menu sesuai permission]
```

---

*Diperbarui terakhir: 2026-12-18. Jika ada perubahan arsitektur besar, perbarui file ini.*
