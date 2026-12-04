# Alur Kerja Supabase KasKita

Dokumen ini menjadi panduan untuk perubahan schema/database KasKita, termasuk untuk AI agent. Migration adalah catatan resmi perubahan schema; perubahan langsung di Studio atau SQL Editor tidak otomatis tersimpan di Git.

## Lingkungan

- **Lokal**: Supabase CLI menjalankan stack Docker tersendiri. Frontend lokal harus menggunakan URL dan key lokal di `.env.local`, bukan kredensial hosted.
- **Production**: Supabase hosted dengan schema `public`. Build production FE selalu memilih `public`.
- Frontend dan Edge Functions aplikasi menggunakan schema `public` secara tetap, baik saat berjalan di localhost maupun production. Tidak ada lagi pemilihan schema `dev` melalui environment variable atau request.
- Edge Function reset password lokal memerlukan `DEFAULT_RESET_PASSWORD` di `supabase/functions/.env` dan `APP_ORIGINS` yang sesuai; file itu diabaikan Git dan bukan bagian dari `.env.local` frontend. Runtime lokal sudah menyediakan `SUPABASE_SERVICE_ROLE_KEY`.
- `git push` dan deploy Vercel tidak menerapkan migration ke database. Perubahan database production harus diterapkan terpisah dan ditinjau.

Jangan pernah mencatat nilai API key, password, token, atau secret di dokumen atau file yang di-commit. Jangan menggunakan service-role key di frontend.

## Status dan catatan penting

Status terakhir diverifikasi pada 2026-12-03:

- Root Git saat ini adalah `FE`.
- Folder Supabase CLI berada di `FE/supabase/`, satu repository dengan frontend, sehingga konfigurasi, migrations, dan Edge Functions dapat di-commit bersama kode aplikasi.
- Schema `public` lokal pernah diselaraskan langsung dengan production; diff saat penyelarasan tersebut kosong. Production hanya dibaca selama penyelarasan tersebut.
- Penyelarasan langsung tadi **belum direkam sebagai migration**. Karena itu, `supabase db reset` dapat menghilangkan sebagian hasil penyelarasan tersebut, dan diff migration berikutnya bisa mencampur perubahan lama dengan perubahan baru.
- Setelah penyelarasan, ditemukan RPC `public.get_warga_profile` yang masih mencoba membaca nomor telepon dari `dev.warga_pii`. Migration `20261203000500_fix_warga_profile_public_pii_schema.sql` memperbaikinya agar menggunakan schema `public`. Migration ini diterapkan ke database lokal; production belum diubah.
- Audit lanjutan menemukan RPC publik yang masih memeriksa `dev.users` saat menghapus warga. Migration `20261203000600_use_public_only_in_public_rpcs.sql` mengubah pemeriksaan itu menjadi pengecekan dinamis opsional, sehingga aman ketika schema `dev` tidak ada.
- Sebelum migration korektif, history lokal dan production cocok sampai `20261203000400`. Local kini memiliki migration `20261203000500` dan `20261203000600`; production belum menerima keduanya.
- Migration `20261204000100_mask_warga_phone_for_non_staff.sql` membatasi helper nomor: pemilik data, Sekretaris, dan Admin dapat memperoleh nomor lengkap; role lain hanya mendapat nomor tersamar. Migration sudah diterapkan ke database lokal; production belum diubah.
- Migration `20261204000200_format_masked_warga_phone.sql` mengubah tampilan nomor tersamar menjadi tiga digit awal, minimal empat tanda `*`, dan empat digit akhir (contoh `081****1928`), serta memperbarui nomor tersamar yang sudah tersimpan. Migration sudah diterapkan dan contoh format sudah diverifikasi di database lokal; production belum diubah.
- Migration `20261204000300_mask_own_warga_profile_phone.sql` membuat RPC profil tidak mengirim nomor lengkap kepada akun WARGA, termasuk pemilik nomor; dashboard hanya menampilkan `phoneMasked`. Nomor lengkap di profil tetap tersedia untuk Sekretaris/Admin. Migration sudah diterapkan ke database lokal; production belum diubah.
- Migration `20261204000400_verify_auth_user_token_normalization.sql` menyediakan pemeriksaan token Auth yang hanya dapat dipanggil `service_role`. `20261204000500_reload_auth_token_verifier_schema.sql` memuat ulang schema cache PostgREST agar RPC tersebut segera tersedia. Keduanya sudah diterapkan ke database lokal; production belum diubah.
- `admin-user-management` kini memverifikasi hasil normalisasi dua kali dan membatalkan pembuatan akun jika kolom tetap `NULL`. Restart `supabase functions serve` lokal agar runtime memakai perubahan ini; production perlu deploy ulang Edge Function setelah migration diterapkan.
- Migration `20261204000600_track_treasury_receipts.sql` mencatat serah-terima pembayaran. Hanya pemasukan yang sudah diterima role `BENDAHARA` masuk saldo resmi; transaksi terverifikasi oleh role lain menunggu konfirmasi penerimaan Bendahara utama. Migration sudah diterapkan ke database lokal; production belum diubah.
- Masalah pembuatan akun berulang berasal dari `RbacManagementPanel` yang memanggil RPC lama `public.admin_create_user` sebelum Edge Function; jalur RPC dapat memakai Auth user lama yang tokennya `NULL`. Pembuatan akun UI kini langsung memakai `admin-user-management`, dan migration `20261204000700_disable_legacy_admin_user_creation_rpc.sql` mencabut akses client ke RPC lama. Migration sudah diterapkan ke database lokal; production belum diubah.
- GoTrue pernah gagal login dengan `sql: Scan error ... confirmation_token ... converting NULL to string`. Untuk akun yang dibuat langsung melalui Supabase Studio, jalankan `public.normalize_auth_user_tokens('<AUTH_USER_UUID>'::uuid)` sebelum login; Edge Functions pembuatan akun aplikasi sudah menjalankan normalisasi otomatis. `auth.users` dikelola Supabase dan tidak boleh diubah dengan migration yang mengasumsikan ownership tabel.

Sebelum mengandalkan reset lokal atau push migration lain ke production, rekonsiliasi dahulu schema hasil penyelarasan dengan migration history. Jangan membuat migration yang sekadar mengulang DDL yang sudah ada di production tanpa memeriksa dampaknya.

Migration lama dan skrip maintenance dual-schema masih dapat memuat kata atau logika `dev` untuk menjaga riwayat database. Jangan menjalankan skrip manual legacy; perubahan baru harus menggunakan migration timestamped yang menargetkan `public`.

Jalankan Supabase CLI dari root repository `FE`, yaitu folder yang berisi `package.json` dan `supabase/config.toml`. Folder `supabase/.temp/` dan `supabase/.branches/` berisi state lokal CLI dan diabaikan Git; jangan menambahkan file lokal atau secret dari sana ke commit.

## Membuat perubahan schema

Setelah status migration direkonsiliasi:

1. Pastikan Docker Supabase lokal berjalan dan frontend menunjuk ke database lokal dengan schema yang dimaksud.
2. Dari root repository `FE`, buat migration baru:

   ```powershell
   supabase migration new add_nama_perubahan
   ```

3. Tulis perubahan SQL pada file timestamped yang dibuat di `supabase/migrations/`. Gunakan nama schema secara eksplisit, seperti `public.nama_tabel`, untuk perubahan production `public`. Sertakan perubahan terkait seperti RLS policy, grants, index, function, trigger, dan view bila diperlukan.
4. Terapkan migration ke database lokal dan uji aplikasi:

   ```powershell
   supabase migration up
   ```

5. Periksa hasilnya di Supabase Studio lokal, lalu uji alur FE terkait. Commit file migration ke Git bersama perubahan aplikasi.

Jika perubahan sudah dibuat langsung di database lokal lewat Studio/SQL Editor, gunakan `supabase db diff -f nama_perubahan` untuk menghasilkan draft migration, lalu tinjau SQL tersebut dengan teliti. Jangan langsung menganggap hasil diff hanya berisi perubahan terbaru, terutama sebelum rekonsiliasi pada bagian status di atas.

## Akun Auth yang dibuat manual

Jika akun dibuat langsung melalui Supabase Studio, jalankan normalisasi token untuk UUID akun sebelum mencoba login:

```sql
select public.normalize_auth_user_tokens('<AUTH_USER_UUID>'::uuid);
```

Langkah ini hanya menormalkan field Auth yang mungkin bernilai `NULL`; pembuatan akun tersebut tetap perlu profil yang sesuai di `public.users`. Alur pembuatan akun melalui Edge Function aplikasi sudah memanggil fungsi normalisasi.

## Menerapkan ke production

Setelah migration ditinjau, diuji di lokal, dan tersimpan di Git:

1. Pastikan project yang ditautkan adalah project production yang benar.
2. Tinjau migration pending sebelum menjalankannya:

   ```powershell
   supabase db push --dry-run --remote
   ```

3. Jika target dan operasi SQL sudah dipastikan benar, terapkan:

   ```powershell
   supabase db push --remote
   ```

Jangan sertakan seed lokal/demo saat push ke production. Hindari perubahan schema langsung di production karena perubahan semacam itu tidak otomatis tercatat di migration history. Untuk operasi destructive, buat dan periksa backup terlebih dahulu.

## Reset lokal dan data

- `supabase db reset` menghapus lalu membuat ulang database lokal, menerapkan ulang migration dan seed. Data lokal yang tidak dibuat ulang oleh seed akan hilang.
- Jangan jalankan `supabase db reset` terhadap project hosted.
- Migration mengubah schema/data melalui SQL; `git push` sendiri tidak menyalin data lokal ke production.
- Seed demo dan seed admin lokal hanya untuk database lokal. Jangan menerapkannya ke production.

## Panduan untuk AI agent

- Periksa dokumen ini dan `supabase/migrations/` sebelum mengubah schema.
- Jangan mengubah database production, menjalankan `db push`, atau menjalankan operasi destructive tanpa permintaan dan konfirmasi eksplisit pengguna.
- Jangan mengubah file migration lama yang sudah diterapkan; buat migration baru, kecuali pengguna meminta strategi rekonsiliasi khusus.
- Pastikan migration berada di root Git dan menjadi satu-satunya sumber resmi untuk perubahan schema.
- Jangan membaca, menampilkan, atau menyalin nilai secret ke output, dokumentasi, maupun source code.

Untuk langkah setup CLI, seed, akun lokal, dan deploy Edge Function, lihat [panduan Supabase project](../supabase/README.md).
