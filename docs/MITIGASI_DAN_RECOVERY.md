# Mitigasi & Pemulihan Bencana (Disaster Recovery) — KasKita

Dokumen ini menjadi panduan operasional saat terjadi kendala di lingkungan production **KasKita** (`kas-blok` di Supabase & frontend di Vercel), sekaligus menjelaskan fungsi **4 file backup SQL** dan langkah pemulihannya secara aman.

---

## 1. Penjelasan File Backup SQL & Aset Non-SQL

> **Penting:** Secara default, `supabase db dump` hanya membackup **struktur (DDL)** tanpa isi datanya kecuali diberi flag `--data-only`. Karena itu, backup database KasKita yang lengkap terdiri dari **6 file SQL** (pasangan struktur + data untuk 3 schema: `public`, `app_private`, dan `auth`):

| No | Pola Nama File | Isi Backup | Fungsi Saat Pemulihan |
|---|---|---|---|
| 1 | `schema_YYYY-MM-DD.sql` | Struktur `public` (tabel, view, RLS policy, trigger, function/RPC, constraint, index) | Membangun ulang struktur aplikasi beserta seluruh aturan keamanan & RPC |
| 2 | `data_public_YYYY-MM-DD.sql` | Seluruh baris data schema `public` (`roles`, `menus`, `role_menus`, `houses`, `warga`, **`warga_pii`**, `users`, `finance_funds`, `bills`, `payments`, `expenses`, `ronda_schedules`, `pengurus_members`, `resident_documents`) | Mengembalikan seluruh data warga, nomor HP terenkripsi (`warga_pii`), tagihan, transaksi kas, dan jadwal ronda |
| 3 | `app_private_YYYY-MM-DD.sql` | Struktur schema `app_private` (`pii_keys` & helper internal PII) | Menyiapkan tabel kunci enkripsi & helper `app_private` |
| 4 | `data_app_private_YYYY-MM-DD.sql` | Data pada `app_private.pii_keys` (kunci AES-256 `warga_phone_aes256`) | **Wajib ada** agar nomor HP di `public.warga_pii` tetap bisa didekripsi |
| 5 | `auth_YYYY-MM-DD.sql` | Struktur schema `auth` | Referensi struktur `auth` bawaan Supabase |
| 6 | `data_auth_YYYY-MM-DD.sql` | Data akun autentikasi (`auth.users`, `auth.identities`, dll.) | Mengembalikan akun login & UUID user yang terhubung ke `public.users.id` |

### Aset yang TIDAK Tercakup di Dalam File SQL
Keenam file `*.sql` di atas **tidak** mencadangkan komponen berikut sehingga perlu dibackup terpisah:
- **Supabase Storage (`payment-proofs` & `resident-documents`)**: foto bukti transfer warga, foto nota pengeluaran bendahara, serta foto KTP/KK warga.
- **Supabase Edge Function Secrets & Vault**: `APP_ORIGINS`, `DEFAULT_RESET_PASSWORD`, `RESIDENT_DOCUMENT_CLEANUP_SECRET`, serta entri `vault.decrypted_secrets` (jika penjadwalan cleanup otomatis dipakai).
- **Vercel Environment Variables**: `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`.
- **Android Release Keystore (`*.keystore` / `*.jks`)**: jika suatu saat merilis APK bertanda tangan ke Google Play / distribusi resmi.

### Lokasi Penyimpanan & Jadwal yang Disarankan
- **Lokasi:** Simpan di luar folder repository Git (misal `D:\BackupKasKita\`), idealnya ditambah salinan terenkripsi di cloud pribadi (Google Drive/OneDrive privat) dan/atau flashdisk offline. **Jangan pernah menaruh file `.sql`, foto KTP/KK, atau daftar secret di dalam folder Git.**
- **Jadwal:**
  - **Wajib** sebelum menjalankan `supabase db push --remote`, `supabase functions deploy`, atau perubahan manual lewat Dashboard.
  - **Rutin:** mingguan setelah transaksi kas aktif, atau minimal sebulan sekali.

---

## 2. Perintah Backup Standar

Selalu jalankan dari root repository **`FE`** (`D:\PRIBADI\Learning\KeunganForum\FE`) dan pastikan target project yang tampil di CLI adalah **`kas-blok`**:

```powershell
cd D:\PRIBADI\Learning\KeunganForum\FE
New-Item -ItemType Directory -Force -Path D:\BackupKasKita

# 1. Struktur schema public
supabase db dump --remote -f D:\BackupKasKita\schema_YYYY-MM-DD.sql

# 2. Data pada schema public (termasuk warga_pii)
supabase db dump --remote --data-only --use-copy -f D:\BackupKasKita\data_public_YYYY-MM-DD.sql

# 3. Struktur schema app_private
supabase db dump --remote --schema app_private -f D:\BackupKasKita\app_private_YYYY-MM-DD.sql

# 4. Data schema app_private (kunci enkripsi AES-256 pii_keys — WAJIB untuk dekripsi nomor HP)
supabase db dump --remote --schema app_private --data-only --use-copy -f D:\BackupKasKita\data_app_private_YYYY-MM-DD.sql

# 5. Struktur schema auth
supabase db dump --remote --schema auth -f D:\BackupKasKita\auth_YYYY-MM-DD.sql

# 6. Data schema auth (akun login auth.users & auth.identities — WAJIB untuk login)
supabase db dump --remote --schema auth --data-only --use-copy -f D:\BackupKasKita\data_auth_YYYY-MM-DD.sql
```

Setelah selesai, pastikan semua file hasil dump benar-benar ada dan ukurannya tidak `0` byte:

```powershell
Get-ChildItem D:\BackupKasKita\*.sql | Select-Object Name, Length, LastWriteTime
```

---

## 3. Aturan Emas Saat Terjadi Insiden

1. **Jangan panik & JANGAN PERNAH menjalankan `supabase db reset --remote`** — perintah ini menghapus isi database production.
2. **Pastikan direktori aktif adalah `FE/`** dan target project Supabase adalah **`kas-blok`** (jangan pernah jalankan CLI dari folder induk bila ada folder `.temp` lama yang tertaut ke project lain).
3. **Ambil snapshot kondisi saat ini sebelum melakukan restore/overwrite** (simpan ke subfolder `D:\BackupKasKita\pre-recovery\`), meskipun database sedang bermasalah — siapa tahu sebagian transaksi terbaru masih perlu diselamatkan.
4. **Uji restore di Docker lokal (`supabase start`) atau project Supabase terpisah terlebih dahulu** sebelum menyentuh database production.
5. **Jangan pernah mengedit file migrasi lama** yang sudah tercatat diterapkan di production; perbaikan selalu dibuat lewat file migrasi baru (`supabase migration new ...`).

---

## 4. Panduan Mitigasi per Skenario

### Skenario A — Bug UI / Error Setelah Deploy Frontend (Vercel)

**Gejala:** Halaman kosong, crash JavaScript, tombol tidak merespons, atau salah tampilan setelah `git push`.

1. **Rollback instan (tanpa mengubah Git):**
   - Buka **Vercel Dashboard → Project KasKita → Deployments**.
   - Pilih deployment stabil sebelumnya → klik menu `...` → **Promote to Production** *(selesai dalam beberapa detik)*.
2. **Rollback permanen di Git:**
   ```powershell
   cd D:\PRIBADI\Learning\KeunganForum\FE
   git log -n 5 --oneline
   git revert <COMMIT_HASH_BERMASALAH>
   git push
   ```
3. Jika aplikasi Android APK masih memakai cache WebView lama, minta pengguna menutup penuh aplikasi lalu membukanya kembali (atau cek konfigurasi `server.url` jika ada pembaruan native).

---

### Skenario B — Error Setelah `supabase db push --remote` (Migrasi SQL)

**Gejala:** Query/RPC gagal di frontend, error RLS/izin (`permission denied`), atau migrasi gagal di tengah jalan.

1. Buka **Supabase Dashboard → `kas-blok` → Logs → Postgres Logs** untuk membaca pesan error pastinya.
2. Cek status riwayat migrasi dari `FE/`:
   ```powershell
   cd D:\PRIBADI\Learning\KeunganForum\FE
   supabase migration list --remote
   ```
3. Jangan mengubah isi file migrasi yang sudah masuk riwayat remote. Buat migrasi korektif baru:
   ```powershell
   supabase migration new fix_nama_perbaikan
   ```
4. Tulis SQL perbaikan, uji di lokal (`supabase start` + `supabase migration up`), cek dry-run, lalu dorong ke production:
   ```powershell
   supabase db push --dry-run --remote
   supabase db push --remote
   ```

---

### Skenario C — Data Terhapus atau Salah Ubah Sebagian (Kasus Parsial)

**Gejala:** Beberapa rumah/warga terhapus atau status tagihan/pembayaran salah ubah, tetapi mayoritas database masih normal dan transaksi baru terus masuk. **Hindari full restore** agar transaksi sesudah waktu backup tidak ikut hilang.

1. Jalankan Supabase lokal (`supabase start`) atau buat database sementara untuk memulihkan `data_public_*.sql` secara terisolasi.
2. Cari dan ekstrak hanya baris yang hilang (misal baris tertentu pada `houses`, `warga`, `public.warga_pii`, atau `bills`/`payments`) serta periksa ID relasinya (`house_id`, `warga_id`, `fund_id`).
3. Jalankan `INSERT ... ON CONFLICT DO NOTHING` (atau `UPDATE` terarah) terhadap baris yang terdampak saja setelah diverifikasi di lokal.
4. Uji tampilannya di aplikasi untuk memastikan saldo dan relasi tetap konsisten.

---

### Skenario D — Restore Penuh Database dari File SQL Backup

**Gejala:** Kerusakan data meluas / pindah ke project Supabase baru dari nol.

Karena koneksi langsung Supabase memakai IPv6, gunakan **Session Pooler URL (IPv4, port 5432)** dari **Supabase Dashboard → Connect → Session pooler** pada parameter `psql`:

```powershell
# Contoh format (ganti PASSWORD_ANDA, REGION, dan pastikan bukan Transaction Pooler port 6543):
$DB_URL = "postgresql://postgres.<PROJECT_REF>:PASSWORD_ANDA@aws-0-<REGION>.pooler.supabase.com:5432/postgres"
```

**Urutan restore yang aman:**

1. **Uji dulu di lokal/staging.** Pastikan tidak ada typo atau error relasi.
2. **Pulihkan schema & data `app_private` terlebih dahulu** (agar kunci enkripsi `app_private.pii_keys` & helper PII tersedia sebelum view/RPC `public` dibuat):
   ```powershell
   psql "$DB_URL" -v ON_ERROR_STOP=1 -f D:\BackupKasKita\app_private_YYYY-MM-DD.sql
   psql "$DB_URL" -v ON_ERROR_STOP=1 -f D:\BackupKasKita\data_app_private_YYYY-MM-DD.sql
   ```
3. **Pulihkan data `auth` (`auth.users`, `auth.identities`):**
   - Schema `auth` dikelola oleh Supabase (punya owner internal GoTrue/Supabase). Jika Anda memulihkan ke project Supabase baru yang sudah memiliki schema `auth` bawaan, gunakan file **`data_auth_YYYY-MM-DD.sql`** (data-only) agar tidak bentrok dengan DDL sistem `auth`:
     ```powershell
     psql "$DB_URL" -v ON_ERROR_STOP=1 -f D:\BackupKasKita\data_auth_YYYY-MM-DD.sql
     ```
   - *(Jika menguji ke database PostgreSQL kosong non-Supabase, pulihkan `auth_YYYY-MM-DD.sql` lebih dulu sebelum `data_auth_YYYY-MM-DD.sql`.)*
4. **Pulihkan struktur `public`:**
   - Pada project/database kosong, pulihkan `schema_YYYY-MM-DD.sql` **atau** jalankan `supabase db push` dari `FE/supabase/migrations/`:
     ```powershell
     psql "$DB_URL" -v ON_ERROR_STOP=1 -f D:\BackupKasKita\schema_YYYY-MM-DD.sql
     ```
5. **Pulihkan data `public` (termasuk `public.warga_pii`):**
   ```powershell
   psql "$DB_URL" -v ON_ERROR_STOP=1 -f D:\BackupKasKita\data_public_YYYY-MM-DD.sql
   ```
   Lalu jalankan normalisasi token Auth setelah struktur `public` & data `auth.users` masuk agar akun tidak terkena error login `confirmation_token NULL`:
   ```sql
   select public.normalize_auth_user_tokens(id) from auth.users;
   ```
6. **Verifikasi jumlah baris & muat ulang cache PostgREST + sinkronkan sequence:**
   - Cek cepat jumlah baris kunci:
     ```sql
     select 'houses' as tabel, count(*) from public.houses
     union all select 'warga', count(*) from public.warga
     union all select 'warga_pii', count(*) from public.warga_pii
     union all select 'pii_keys', count(*) from app_private.pii_keys
     union all select 'auth.users', count(*) from auth.users
     union all select 'public.users', count(*) from public.users
     union all select 'bills', count(*) from public.bills
     union all select 'payments', count(*) from public.payments
     union all select 'expenses', count(*) from public.expenses;
     ```
   - Setelah restore `--data-only`, pastikan sequence auto-increment (`houses_id_seq`, `bills_id_seq`, `payments_id_seq`, `expenses_id_seq`, `finance_funds_id_seq`, `warga_id_seq`, `ronda_schedules_id_seq`, `pengurus_members_id_seq`, `resident_documents_id_seq`, `roles_id_seq`, `menus_id_seq`) tidak tertinggal dari `MAX(id)` agar insert baru tidak error `duplicate key`.
   - Jalankan di SQL Editor:
     ```sql
     do $$
     declare
       seq record;
       max_id bigint;
     begin
       for seq in
         select
           c.relname as table_name,
           a.attname as column_name,
           pg_get_serial_sequence(format('public.%I', c.relname), a.attname) as seq_name
         from pg_class c
         join pg_namespace n on n.oid = c.relnamespace
         join pg_attribute a on a.attrelid = c.oid
         where n.nspname = 'public'
           and c.relkind = 'r'
           and a.attnum > 0
           and not a.attisdropped
           and pg_get_serial_sequence(format('public.%I', c.relname), a.attname) is not null
       loop
         execute format('select coalesce(max(%I), 0) from public.%I', seq.column_name, seq.table_name) into max_id;
         if max_id > 0 then
           execute format('select setval(%L, %s, true)', seq.seq_name, max_id);
         end if;
       end loop;
     end $$;

     notify pgrst, 'reload schema';
     ```
7. **Pulihkan Storage & Edge Functions** (jika pindah ke project baru): buat bucket `payment-proofs` dan `resident-documents`, unggah ulang file backup storage, set ulang Edge Function secrets (`APP_ORIGINS`, `DEFAULT_RESET_PASSWORD`, `RESIDENT_DOCUMENT_CLEANUP_SECRET`), lalu deploy seluruh Edge Functions dan perbarui env vars Vercel.

---

### Skenario E — Edge Function Error / CORS Ditolak (401 / 403 / 500)

**Gejala:** Aktivasi warga (`claim-warga-account`), manajemen akun admin (`admin-user-management`), reset password (`reset-warga-password`), atau pengelolaan penyewa (`tenant-user-management`) gagal dengan error CORS atau 500.

1. Buka **Supabase Dashboard → `kas-blok` → Edge Functions → Logs** pada fungsi yang gagal.
2. Periksa daftar secret (aman, tidak menampilkan nilai asli):
   ```powershell
   cd D:\PRIBADI\Learning\KeunganForum\FE
   supabase secrets list
   ```
3. Pastikan:
   - `APP_ORIGINS` mencakup domain produksi (`https://kas-forum.vercel.app`, tanpa spasi/typo atau trailing slash `/`).
   - `DEFAULT_RESET_PASSWORD` terisi (untuk `admin-user-management` & `reset-warga-password`).
   - `RESIDENT_DOCUMENT_CLEANUP_SECRET` terisi dan cocok dengan Vault jika job cleanup aktif.
4. Jika error disebabkan kode Edge Function terbaru, checkout commit sebelumnya di folder sementara/branch lalu deploy ulang fungsi terkait dari commit stabil tersebut:
   ```powershell
   supabase functions deploy <NAMA_FUNGSI>
   ```

---

### Skenario F — Kebocoran Secret atau Akun Pengurus Diretas

**Gejala:** Secret/password sempat ter-commit ke Git, perangkat pengurus hilang, atau ada transaksi mencurigakan.

1. **Segera nonaktifkan akun terdampak** lewat menu **Manajemen RBAC** (akun ADMIN) atau lewat **Supabase Dashboard → Authentication → Users** (ban/delete sementara).
2. **Putar ulang (rotate) seluruh kredensial/secret yang berpotensi bocor:**
   - Ubah `DEFAULT_RESET_PASSWORD` & `RESIDENT_DOCUMENT_CLEANUP_SECRET`:
     ```powershell
     supabase secrets set DEFAULT_RESET_PASSWORD="PASSWORD_BARU_KUAT"
     supabase secrets set RESIDENT_DOCUMENT_CLEANUP_SECRET="TOKEN_ACAK_BARU"
     ```
   - Jika memakai Supabase Vault untuk cleanup, perbarui secret `resident_document_cleanup_token` di Vault agar sama dengan yang baru.
   - Jika password database atau `service_role` key bocor: segera reset password DB & regenerate API keys di **Supabase Dashboard → Project Settings**, perbarui `VITE_SUPABASE_URL` / `VITE_SUPABASE_ANON_KEY` di Vercel, lalu **redeploy** Vercel dan **deploy ulang** seluruh Edge Functions.
3. Audit tabel `payments`, `expenses`, `v_verification_log`, serta `auth.audit_log_entries` untuk memastikan tidak ada mutasi tanpa izin.

---

## 5. Checklist Verifikasi Pasca-Pemulihan

Setelah melakukan mitigasi atau pemulihan apa pun, verifikasi butir-butir berikut sebelum menyatakan sistem pulih penuh:

- [ ] **Login & Sesi:** Login akun **Warga**, **Bendahara**, **Sekretaris**, **Ketua**, dan **Admin** berhasil; pengguna baru/reset password otomatis diarahkan ke `/change-password`.
- [ ] **Ringkasan Kas Resmi:** Angka `currentBalance`, `totalIncome`, `totalCash`, `totalTransfer`, dan `totalExpense` di dashboard sesuai catatan kas bendahara.
- [ ] **Privasi PII:** Akun **Warga** melihat nomor HP tersamar (`081****1928`), sedangkan **Sekretaris** dan **Admin** dapat melihat nomor lengkap.
- [ ] **Bukti Storage:** Pratinjau foto bukti transfer warga, bukti nota pengeluaran bendahara, dan dokumen KTP/KK di Sekretaris terbuka normal tanpa error 404/403.
- [ ] **Alur Inti Transaksi:** Daftar tagihan warga, antrean verifikasi bendahara, form pembayaran tunai & prabayar, serta jadwal ronda tampil lengkap.
- [ ] **Sinkronisasi Kode & Migrasi:** `supabase migration list --remote` menunjukkan semua migrasi lokal dan remote sejajar, serta `npm run lint` dan `npm run build` di `FE/` lulus tanpa error.

---

## 6. Referensi Terkait

- [AGENTS.md](./AGENTS.md) — arsitektur aplikasi & konvensi kode
- [ALUR_PEMBAYARAN.md](./ALUR_PEMBAYARAN.md) — alur tagihan, pembayaran & verifikasi
- [supabase-workflow.md](./supabase-workflow.md) — alur kerja migrasi database & status terkini
- [Panduan Supabase Project](../supabase/README.md) — setup CLI, seed, akun lokal & Edge Functions
