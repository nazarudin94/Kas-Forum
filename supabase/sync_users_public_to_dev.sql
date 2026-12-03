-- =========================================================================
-- SQL SINKRONISASI USER DARI PUBLIC KE DEV (Jika User Baru Masuk ke Public)
-- =========================================================================

-- 1. Pindahkan/Salin akun users yang ada di public ke dev
insert into dev.users (id, username, full_name, role_id, warga_id, must_change_password, is_active, created_at, updated_at)
select u.id, u.username, u.full_name, u.role_id, u.warga_id, u.must_change_password, u.is_active, u.created_at, u.updated_at
from public.users u
where not exists (
  select 1 from dev.users d where d.id = u.id
)
on conflict (id) do update set
  username = excluded.username,
  full_name = excluded.full_name,
  role_id = excluded.role_id,
  warga_id = excluded.warga_id,
  is_active = excluded.is_active,
  must_change_password = excluded.must_change_password,
  updated_at = excluded.updated_at;

-- 2. Hapus dari public jika memang user tersebut seharusnya hanya ada di dev
-- (Opsional - jalankan jika ingin membersihkan tabel public.users dari user test dev):
-- delete from public.users where id not in (select id from dev.users where role_id = (select id from dev.roles where role_key = 'ADMIN'));
