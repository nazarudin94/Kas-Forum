-- Migration: Kosongkan seluruh data warga, rumah, tagihan rumah, pembayaran warga,
-- serta akun pengguna (auth.users & public.users) yang memiliki role WARGA.
-- Akun pengurus (ADMIN, BENDAHARA, KETUA, role custom) dan master role/menu/pos tetap dipertahankan.
-- Dibuat: 2026-11-27

do $$
declare
  warga_user_ids uuid[];
begin
  -- 1. Ambil seluruh UUID akun dengan role WARGA
  select coalesce(array_agg(u.id), '{}'::uuid[])
  into warga_user_ids
  from public.users u
  join public.roles r on r.id = u.role_id
  where r.role_key = 'WARGA';

  -- 2. Hapus pembayaran yang terkait rumah / tagihan / diajukan oleh akun WARGA
  delete from public.payments
  where house_id is not null
     or bill_id is not null
     or submitted_by = any(warga_user_ids);

  -- 3. Hapus pengeluaran bila ada yang tercatat oleh akun WARGA (pengaman FK on delete restrict)
  delete from public.expenses
  where created_by = any(warga_user_ids);

  -- 4. Hapus akun dari auth.users (otomatis cascade ke public.users, sessions, identities)
  if cardinality(warga_user_ids) > 0 then
    delete from public.users where id = any(warga_user_ids);
    delete from auth.users where id = any(warga_user_ids);
  end if;

  -- 5. Hapus seluruh tagihan rumah & kode klaim rumah
  delete from public.bills;
  delete from public.house_claim_codes;

  -- 6. Hapus seluruh data warga lalu seluruh data rumah (warga -> houses memiliki on delete restrict)
  delete from public.warga;
  delete from public.houses;
end;
$$;

-- Reset sequence ID rumah, warga, dan tagihan kembali mulai dari 1
alter table public.houses alter column id restart with 1;
alter table public.warga alter column id restart with 1;
alter table public.bills alter column id restart with 1;
