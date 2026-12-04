# Supabase KasKita

Supabase menyediakan PostgreSQL, Auth, RLS, dan RPC untuk FE. Backend MySQL/Fastify yang ada belum dihapus; setelah FE dialihkan, backend lama tidak lagi digunakan oleh FE.

## Menerapkan ke project Supabase yang di-host

### Instal Supabase CLI di Windows

CLI perlu diinstal di komputer terlebih dahulu; `supabase login` tidak menginstalnya. Cara yang direkomendasikan Supabase untuk Windows adalah memakai Scoop:

```powershell
scoop bucket add supabase https://github.com/supabase/scoop-bucket.git
scoop install supabase
```

Jika `scoop` belum dikenali, instal Scoop mengikuti [panduan resminya](https://scoop.sh/). Setelah instalasi, tutup lalu buka kembali terminal VS Code dan pastikan CLI tersedia:

```powershell
supabase --version
```

### Terapkan migration dan seed

Jalankan dari root repository `FE`—folder yang berisi `package.json` dan direktori `supabase/`, bukan dari dalam folder `supabase/`:

```sh
supabase login
supabase link --project-ref PROJECT_REF_ANDA
supabase db push --include-seed --remote
```

`db push` menerapkan migration yang belum jalan; `--include-seed` juga menjalankan `supabase/seed.sql`. `--remote` memilih project hosted yang sudah ditautkan; tanpa opsi tersebut CLI dapat mencoba database lokal. Ambil project ref dari URL/API settings Supabase. Perintah ini tidak mereset database, tetapi tetap tinjau migration sebelum menjalankannya. Jangan gunakan `supabase db reset` pada project hosted.

Vercel hanya membangun FE dari Root Directory `FE`, jadi proses ini memang bukan bagian dari deploy Vercel. Jika perintah di atas berhasil, periksa Table Editor untuk tabel `roles`, `menus`, `houses`, `warga`, `finance_funds`, dan `bills`.

Jika `supabase db push` menampilkan `Target: local stack`, tambahkan `--remote` agar CLI memilih project hosted yang sudah ditautkan. Jika project hosted belum ditautkan, jalankan `supabase login` dan `supabase link --project-ref PROJECT_REF_ANDA` terlebih dahulu. Untuk push ke hosted, jangan jalankan `supabase start`.

Migration `20261202000100_normalize_auth_user_tokens.sql` dan `20261202000200_restore_auth_user_token_defaults.sql` memperbaiki record Auth yang sudah ada dan menyediakan RPC normalisasi untuk Edge Function. Jalur Admin memverifikasi token Auth setelah normalisasi sebelum dan sesudah profil dibuat; jika masih `NULL`, pembuatan akun dibatalkan alih-alih menyimpan akun yang gagal login. Migration `20261204000400_verify_auth_user_token_normalization.sql` dan `20261204000500_reload_auth_token_verifier_schema.sql` menyiapkan RPC pemeriksaan tersebut. Restart `supabase functions serve` lokal atau deploy ulang Edge Function `admin-user-management` setelah menerapkan migration. Akun yang dibuat manual melalui Supabase Studio tidak melewati Edge Function; setelah membuatnya, jalankan `public.normalize_auth_user_tokens('<AUTH_USER_UUID>'::uuid)` sebelum login. Jangan mengubah ownership tabel Auth.

## Privasi nomor HP warga

Nomor HP warga disimpan terenkripsi. Di dashboard/profil warga, nomor sendiri pun hanya ditampilkan tersamar, misalnya `081****1928`; nomor lengkap tidak dikirim oleh RPC profil untuk akun WARGA. Sekretaris dan Admin tetap dapat melihat nomor lengkap melalui tampilan pengelolaan yang berizin. Migration `20261204000100_mask_warga_phone_for_non_staff.sql` membatasi akses helper nomor, `20261204000200_format_masked_warga_phone.sql` memperbarui format nomor tersamar yang tersimpan, dan `20261204000300_mask_own_warga_profile_phone.sql` menyamarkan nomor profil sendiri untuk akun WARGA.

## Serah terima pemasukan bendahara

Migration `20261204000600_track_treasury_receipts.sql` memisahkan status pembayaran yang sudah diverifikasi dari uang yang sudah diterima Bendahara utama. Pemasukan yang diverifikasi role selain `BENDAHARA` tidak masuk total pemasukan/saldo resmi sampai Bendahara utama mengonfirmasi penerimaan pada tab **Pemasukan**. Persetujuan oleh role `BENDAHARA` dan pemasukan yang dicatat langsung oleh Bendahara utama tetap dihitung otomatis. Riwayat yang sebelumnya disetujui role `BENDAHARA` ditandai sudah diterima; yang disetujui role lain masuk daftar menunggu serah terima.

## Upload dokumen KTP/KK warga

Migration `20261203000300_resident_document_uploads.sql` menyiapkan bucket privat `resident-documents`, metadata dokumen, RLS untuk akses berkas milik akun sendiri dan pemeriksaan oleh Sekretaris/Admin, serta batas 300 KB per file. Frontend mengubah gambar JPG/PNG/WebP menjadi WebP sebelum upload. Untuk mengaktifkan di project hosted:

1. Terapkan migration dengan `supabase db push --remote`.
2. Deploy fungsi pembersihan berkala:

   ```powershell
   supabase functions deploy resident-document-cleanup --remote=PROJECT_REF
   ```

3. Buat token acak khusus cleanup dan simpan sebagai Edge Function secret:

   ```powershell
   node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
   supabase secrets set RESIDENT_DOCUMENT_CLEANUP_SECRET="TOKEN_ACAK"
   ```

4. Di SQL Editor project, simpan URL, anon key, dan token cleanup ke Supabase Vault:

   ```sql
   select vault.create_secret('https://PROJECT_REF.supabase.co', 'resident_document_cleanup_url');
   select vault.create_secret('ANON_KEY', 'resident_document_cleanup_anon_key');
   select vault.create_secret('TOKEN_ACAK', 'resident_document_cleanup_token');
   ```

   Ganti nilai placeholder secara lokal dan gunakan token yang sama pada langkah sebelumnya. Jangan masukkan service-role key atau token ke file repository, chat, atau log.
5. Jalankan `schedule_resident_document_cleanup.sql` di SQL Editor. Job harian memanggil fungsi cleanup dan menghapus dokumen 30 hari setelah akun dinonaktifkan atau dihapus. Dokumen akun aktif tetap disimpan. Periksa `cron.job` untuk memastikan job terdaftar.

Setup lokal saat ini menggunakan schema `public`, sama seperti production. Jangan jalankan `setup_dev_schema.sql`, `setup_dev_rpc_functions.sql`, atau `sync_users_public_to_dev.sql`; file tersebut adalah skrip legacy yang membuat atau mengisi schema `dev` dan tidak dipakai oleh workflow saat ini. File SQL dual-schema lain di root `supabase/` juga merupakan skrip pemeliharaan lama; gunakan hanya migration timestamped untuk perubahan baru.

## Database lokal

Gunakan Supabase CLI dari root project:

```sh
supabase start
supabase db reset
```

`db reset` hanya mengatur ulang database lokal Docker, lalu menerapkan `migrations/` dan `seed.sql`.

Seed umum hanya mengisi role, menu, dan permission. Untuk memasukkan rumah, warga, pos, tagihan, serta jadwal ronda contoh yang sepenuhnya fiktif ke database lokal, jalankan dari root project:

```powershell
Get-Content -Raw .\supabase\seed_local_demo.sql | docker exec -i supabase_db_kaskita psql -v ON_ERROR_STOP=1 -U postgres -d postgres
```

Jangan gunakan file `seed_local_demo.sql` terhadap project hosted.

Untuk membuat akun ADMIN lokal, buat Auth user terlebih dahulu di Supabase Studio lokal (`http://127.0.0.1:54323`) dengan email `admin@auth.kaskita.invalid`, password pilihan Anda, dan status email terkonfirmasi. Setelah itu, dari root project jalankan:

```powershell
Get-Content -Raw .\supabase\seed_local_admin.sql | docker exec -i supabase_db_kaskita psql -v ON_ERROR_STOP=1 -U postgres -d postgres
```

Seed ini hanya membuat profil `public.users`; seed ini tidak membuat atau mengatur password Auth. Jangan jalankan terhadap project hosted atau menambahkannya ke `seed.sql`.

Migration membuat tabel profil pengguna `public.users` yang terpisah dari data warga `public.warga`. Akun autentikasi tetap berada di `auth.users`; `public.users.id` merujuk ke ID Auth. RBAC disimpan pada `roles`, `menus`, dan `role_menus`; hak akses data diperiksa kembali lewat RLS dan RPC, bukan hanya menyembunyikan menu di FE. Migration admin RBAC menambahkan role `ADMIN`, menu **Manajemen RBAC** untuk pengelolaan akun, dan menu **Role Menu** untuk melihat serta mengatur permission tiap role. Pada **Rekap rumah**, role dengan permission create/update/delete dapat mengelola kode rumah dan nama kepala warga. Aksi hapus menonaktifkan rumah agar riwayat tagihan dan pembayaran tetap tersimpan; permission awal KETUA di seed mencakup CRUD.

## Membuat akun

Seed menyiapkan role, menu, dan permission, termasuk `ADMIN`. Seed tidak membuat rumah/warga, akun Auth, atau password default.

Untuk pembuatan akun dari aplikasi, gunakan **Manajemen RBAC**. Aksi ini harus melalui Edge Function `admin-user-management` agar token Auth dinormalisasi dan diverifikasi sebelum profil disimpan. RPC lama `public.admin_create_user` dinonaktifkan untuk client; jangan panggil RPC tersebut langsung.

1. Buat akun melalui Supabase Auth Dashboard dengan email alias yang memakai pola `<username-lowercase>@auth.kaskita.invalid`, misalnya `admin@auth.kaskita.invalid`. Nonaktifkan konfirmasi email untuk penggunaan alias ini.
2. Salin UUID akun Auth. Sebelum membuat profil, normalisasi field token Auth yang mungkin bernilai `NULL`:

   ```sql
   select public.normalize_auth_user_tokens('<AUTH_USER_UUID>'::uuid);
   ```

3. Jalankan insert profil berikut di SQL Editor. Untuk akun ADMIN pertama, gunakan `ADMIN` dan `NULL` sebagai `warga_id`; setelah login, gunakan **Manajemen RBAC** untuk akun dan **Role Menu** untuk permission tiap role.

   ```sql
   insert into public.users (id, username, full_name, role_id, warga_id)
   select
     '<AUTH_USER_UUID>'::uuid,
     '<USERNAME>',
     '<NAMA LENGKAP>',
     r.id,
     null
   from public.roles r
   where r.role_key = 'ADMIN';
   ```

`must_change_password` default-nya aktif. Untuk akun lain, pilih role sesuai kebutuhan; akun `WARGA` harus memiliki `warga_id` yang menunjuk record warga, sedangkan pengurus tidak boleh memiliki `warga_id`. Lindungi akun ADMIN dan jangan menghapus role ADMIN terakhir yang masih aktif.

`seed_local_admin.sql` juga menormalisasi field token Auth sebelum membuat profil ADMIN lokal.

## Reset password warga

Migration reset password menambahkan permission **Reset Password Warga** pada menu Role Menu dan memberikan akses awal kepada Sekretaris. Tombol tersedia di **Rekap rumah** untuk akun pemilik dan di **Akun penyewa** untuk akun penyewa. Untuk memberi akses ke role lain, buka **Role Menu**, lalu centang **Lihat** dan **Buat** pada menu **Reset Password Warga**. Role tersebut juga memerlukan akses **Rekap rumah** agar tombolnya muncul.

Untuk pengujian lokal, `DEFAULT_RESET_PASSWORD` harus tersedia di runtime Edge Function; menaruhnya di `.env.local` frontend tidak akan mengaturnya. Buat `supabase/functions/.env` (file ini diabaikan Git) dengan password sementara pilihan Anda dan origin FE lokal:

```env
DEFAULT_RESET_PASSWORD=<PIN_SEMENTARA>
APP_ORIGINS=http://localhost:5173
```

Jalankan dari root `FE`, atau restart proses `functions serve` yang sedang berjalan, agar konfigurasi dimuat:

```powershell
supabase functions serve --env-file supabase/functions/.env
```

Jangan tambahkan `SUPABASE_SERVICE_ROLE_KEY` ke file tersebut; Supabase Edge Runtime lokal sudah menyediakannya. Sesuaikan `APP_ORIGINS` jika FE berjalan di origin lain.

Atur secret `DEFAULT_RESET_PASSWORD` dengan password sementara yang dipilih, lalu deploy fungsi:

```sh
supabase secrets set DEFAULT_RESET_PASSWORD="<PIN_SEMENTARA>"
supabase secrets set APP_ORIGINS="https://nama-project.vercel.app,http://localhost:5173"
supabase functions deploy reset-warga-password
```

Fungsi memverifikasi JWT pemanggil, permission **Reset Password Warga**, dan bahwa target adalah akun WARGA aktif sebelum mengubah password Auth. Password sementara ditampilkan kepada pengurus yang melakukan reset; sampaikan hanya melalui saluran pribadi. Setelah reset, akun diwajibkan mengganti password saat masuk. CORS hanya mengizinkan origin yang tercantum di `APP_ORIGINS`; untuk beberapa origin gunakan daftar dipisahkan koma. Tambahkan origin lokal jika fungsi akan dites dari localhost. Jangan hard-code service-role key atau password sementara di FE.

## Pengelolaan akun ADMIN

Setelah migration RBAC dan migration pengelolaan akun diterapkan, deploy fungsi yang membuat dan memperbarui akun melalui Supabase Auth:

```sh
supabase functions deploy admin-user-management
```

Pastikan secret `APP_ORIGINS` mencakup domain Vercel dan `DEFAULT_RESET_PASSWORD` sudah diatur. Fungsi memakai service-role key hanya di sisi Edge Function; jangan pernah menaruh key tersebut pada environment variable FE. ADMIN hanya mendapat menu Manajemen RBAC dan Role Menu, bukan ringkasan atau halaman transaksi kas. ADMIN dapat membuat user dengan password sementara, mengubah profil/role, menonaktifkan atau mengaktifkan akun, serta mereset password akun non-WARGA. Password sementara reset ditampilkan hanya kepada ADMIN; sampaikan melalui saluran pribadi dan minta pengguna segera menggantinya.

Tombol **Hapus** menghapus login Auth dan profil `public.users` secara permanen, tetapi mempertahankan data rumah/warga serta riwayat keuangan. Penghapusan diblokir jika akun tercatat sebagai pengaju/pemeriksa transaksi, pembuat pengeluaran/pos kas, atau pemeriksa dokumen digital; gunakan **Nonaktifkan** untuk akun yang memiliki riwayat. Penghapusan akun WARGA juga menghapus berkas digital milik akun tersebut. ADMIN aktif terakhir dan akun sendiri tidak dapat dihapus. Akun penyewa dikelola terpisah dari daftar ini.

## Vercel

Jika repository yang ditautkan ke Vercel memiliki root `FE`, gunakan Root Directory `.` (atau biarkan default). Jika repository yang ditautkan adalah monorepo dengan folder `FE/`, pilih `FE`. Panduan build, environment variables, URL Supabase, dan rewrite React Router ada di `../README.md`.

## Migrasi data dari MySQL lama

Migration di repo ini menyiapkan skema PostgreSQL baru; migration tidak menyalin data MySQL yang sudah ada. Akun lama juga perlu dibuat ulang di Supabase Auth dan dipetakan ke `public.users`/`public.warga`. Lakukan ekspor dan impor data setelah UUID Auth serta pemetaan rumah dikonfirmasi; jangan menyalin hash bcrypt MySQL langsung sebagai password Supabase.
