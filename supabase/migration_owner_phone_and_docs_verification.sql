-- =========================================================================
-- MIGRASI: Dukungan Rumah Belum Dihuni, Kontak Pemilik Rumah Kontrakan,
--          dan Verifikasi Administrasi (KTP & KK) oleh Sekretaris
--          (Berlaku untuk Schema dev maupun public)
-- =========================================================================

-- 1. Tambah Kolom & Update Constraint di Tabel houses & warga
-- dev
alter table if exists dev.houses add column if not exists owner_phone text;
alter table if exists dev.houses drop constraint if exists houses_occupancy_status_check;
alter table if exists dev.houses add constraint houses_occupancy_status_check check (occupancy_status in ('OWNER_OCCUPIED', 'RENTED', 'VACANT'));

alter table if exists dev.warga add column if not exists ktp_verified boolean not null default false;
alter table if exists dev.warga add column if not exists kk_verified boolean not null default false;
alter table if exists dev.warga add column if not exists ktp_verified_at timestamptz default null;
alter table if exists dev.warga add column if not exists kk_verified_at timestamptz default null;

-- public
alter table if exists public.houses add column if not exists owner_phone text;
alter table if exists public.houses drop constraint if exists houses_occupancy_status_check;
alter table if exists public.houses add constraint houses_occupancy_status_check check (occupancy_status in ('OWNER_OCCUPIED', 'RENTED', 'VACANT'));

alter table if exists public.warga add column if not exists ktp_verified boolean not null default false;
alter table if exists public.warga add column if not exists kk_verified boolean not null default false;
alter table if exists public.warga add column if not exists ktp_verified_at timestamptz default null;
alter table if exists public.warga add column if not exists kk_verified_at timestamptz default null;

-- 2. Update View v_house_arrears untuk Menampilkan Status Berkas & Kontak Pemilik
-- dev
drop view if exists dev.v_house_arrears cascade;
create view dev.v_house_arrears with (security_invoker = true) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       h.owner_phone,
       w.id as warga_id,
       w.head_name,
       coalesce(w.ktp_verified, false) as ktp_verified,
       coalesce(w.kk_verified, false) as kk_verified,
       app_private.get_warga_phone_masked(w.id) as phone_masked,
       app_private.get_warga_phone_for_manager(w.id) as phone,
       cc.claim_code,
       exists(
         select 1
         from dev.users u
         where u.warga_id = w.id and u.is_active
       ) as has_account,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from dev.houses h
join dev.warga w on w.house_id = h.id
left join dev.house_claim_codes cc on cc.house_id = h.id
left join dev.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, h.owner_phone, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code;

grant select on dev.v_house_arrears to authenticated;

-- public
drop view if exists public.v_house_arrears cascade;
create view public.v_house_arrears with (security_invoker = true) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       h.owner_phone,
       w.id as warga_id,
       w.head_name,
       coalesce(w.ktp_verified, false) as ktp_verified,
       coalesce(w.kk_verified, false) as kk_verified,
       app_private.get_warga_phone_masked(w.id) as phone_masked,
       app_private.get_warga_phone_for_manager(w.id) as phone,
       cc.claim_code,
       exists(
         select 1
         from public.users u
         where u.warga_id = w.id and u.is_active
       ) as has_account,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from public.houses h
join public.warga w on w.house_id = h.id
left join public.house_claim_codes cc on cc.house_id = h.id
left join public.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, h.owner_phone, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code;

grant select on public.v_house_arrears to authenticated;

-- 3. Fungsi Verifikasi Berkas Administrasi (KTP & KK) untuk Sekretaris
-- dev
create or replace function dev.set_warga_doc_verification(
  requested_warga_id bigint default null,
  requested_ktp_verified boolean default false,
  requested_kk_verified boolean default false,
  requested_house_id bigint default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (dev.has_menu_permission('arrears', 'update') or dev.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')) then
    raise exception 'Anda tidak memiliki akses untuk memverifikasi berkas administrasi warga.';
  end if;

  if requested_warga_id is not null then
    update dev.warga
    set ktp_verified = coalesce(requested_ktp_verified, false),
        kk_verified = coalesce(requested_kk_verified, false),
        ktp_verified_at = case when coalesce(requested_ktp_verified, false) then coalesce(ktp_verified_at, now()) else null end,
        kk_verified_at = case when coalesce(requested_kk_verified, false) then coalesce(kk_verified_at, now()) else null end
    where id = requested_warga_id;
  elsif requested_house_id is not null then
    update dev.warga
    set ktp_verified = coalesce(requested_ktp_verified, false),
        kk_verified = coalesce(requested_kk_verified, false),
        ktp_verified_at = case when coalesce(requested_ktp_verified, false) then coalesce(ktp_verified_at, now()) else null end,
        kk_verified_at = case when coalesce(requested_kk_verified, false) then coalesce(kk_verified_at, now()) else null end
    where house_id = requested_house_id;
  else
    raise exception 'ID warga atau ID rumah harus disertakan.';
  end if;

  if not found then
    raise exception 'Data warga tidak ditemukan.';
  end if;
end;
$$;
grant execute on function dev.set_warga_doc_verification(bigint, boolean, boolean, bigint) to authenticated;

-- public
create or replace function public.set_warga_doc_verification(
  requested_warga_id bigint default null,
  requested_ktp_verified boolean default false,
  requested_kk_verified boolean default false,
  requested_house_id bigint default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (public.has_menu_permission('arrears', 'update') or public.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')) then
    raise exception 'Anda tidak memiliki akses untuk memverifikasi berkas administrasi warga.';
  end if;

  if requested_warga_id is not null then
    update public.warga
    set ktp_verified = coalesce(requested_ktp_verified, false),
        kk_verified = coalesce(requested_kk_verified, false),
        ktp_verified_at = case when coalesce(requested_ktp_verified, false) then coalesce(ktp_verified_at, now()) else null end,
        kk_verified_at = case when coalesce(requested_kk_verified, false) then coalesce(kk_verified_at, now()) else null end
    where id = requested_warga_id;
  elsif requested_house_id is not null then
    update public.warga
    set ktp_verified = coalesce(requested_ktp_verified, false),
        kk_verified = coalesce(requested_kk_verified, false),
        ktp_verified_at = case when coalesce(requested_ktp_verified, false) then coalesce(ktp_verified_at, now()) else null end,
        kk_verified_at = case when coalesce(requested_kk_verified, false) then coalesce(kk_verified_at, now()) else null end
    where house_id = requested_house_id;
  else
    raise exception 'ID warga atau ID rumah harus disertakan.';
  end if;

  if not found then
    raise exception 'Data warga tidak ditemukan.';
  end if;
end;
$$;
grant execute on function public.set_warga_doc_verification(bigint, boolean, boolean, bigint) to authenticated;

-- 4. Update save_house_record: Opsional Nomor Pemilik bagi Pengurus saat Input Rumah RENTED
-- dev
create or replace function dev.save_house_record(
  requested_house_id bigint,
  requested_block_code text,
  requested_house_number text,
  requested_head_name text default null,
  requested_occupancy_status text default 'OWNER_OCCUPIED',
  requested_owner_phone text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_block_code text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name text := coalesce(nullif(trim(coalesce(requested_head_name, '')), ''), 'Belum diisi');
  normalized_occupancy text := upper(trim(coalesce(requested_occupancy_status, 'OWNER_OCCUPIED')));
  normalized_owner_phone text := trim(coalesce(requested_owner_phone, ''));
  normalized_house_code text;
  saved_house_id bigint;
  current_period text := to_char(now(), 'YYYY-MM');
begin
  if requested_house_id is null then
    if not (dev.has_menu_permission('arrears', 'create') or dev.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')) then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not (dev.has_menu_permission('arrears', 'update') or dev.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')) then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  if normalized_block_code !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'Kode blok hanya boleh berisi 1 sampai 10 huruf atau angka.';
  end if;
  if normalized_house_number !~ '^[A-Z0-9][A-Z0-9/-]{0,19}$' then
    raise exception 'Nomor rumah tidak valid.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    if exists (select 1 from dev.houses where house_code = normalized_house_code) then
      raise exception 'Rumah dengan kode % sudah terdaftar.', normalized_house_code;
    end if;

    insert into dev.houses (
      block_code,
      house_number,
      house_code,
      occupancy_status,
      owner_phone,
      is_active
    ) values (
      normalized_block_code,
      normalized_house_number,
      normalized_house_code,
      normalized_occupancy,
      case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end,
      true
    )
    returning id into saved_house_id;

    insert into dev.warga (
      house_id,
      head_name
    ) values (
      saved_house_id,
      normalized_head_name
    );

    insert into dev.house_claim_codes (
      house_id,
      claim_code
    ) values (
      saved_house_id,
      dev.generate_random_claim_code()
    )
    on conflict (house_id) do update set claim_code = excluded.claim_code;

    insert into dev.bills (house_id, fund_id, period_key, amount_due, status, notes)
    select saved_house_id, f.id, current_period, coalesce(f.default_dues_amount, 0), 'UNPAID', 'Tagihan iuran periode berjalan saat rumah didaftarkan'
    from dev.finance_funds f
    where f.is_active and f.type = 'REGULAR'
    on conflict (fund_id, house_id, period_key) do nothing;
  else
    if exists (
      select 1
      from dev.houses
      where house_code = normalized_house_code
        and id <> requested_house_id
    ) then
      raise exception 'Rumah dengan kode % sudah digunakan.', normalized_house_code;
    end if;

    update dev.houses
    set block_code = normalized_block_code,
        house_number = normalized_house_number,
        house_code = normalized_house_code,
        occupancy_status = normalized_occupancy,
        owner_phone = case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end
    where id = requested_house_id;

    update dev.warga
    set head_name = normalized_head_name
    where house_id = requested_house_id;

    saved_house_id := requested_house_id;
  end if;

  return saved_house_id;
end;
$$;
grant execute on function dev.save_house_record(bigint, text, text, text, text, text) to authenticated;

-- public
create or replace function public.save_house_record(
  requested_house_id bigint,
  requested_block_code text,
  requested_house_number text,
  requested_head_name text default null,
  requested_occupancy_status text default 'OWNER_OCCUPIED',
  requested_owner_phone text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_block_code text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name text := coalesce(nullif(trim(coalesce(requested_head_name, '')), ''), 'Belum diisi');
  normalized_occupancy text := upper(trim(coalesce(requested_occupancy_status, 'OWNER_OCCUPIED')));
  normalized_owner_phone text := trim(coalesce(requested_owner_phone, ''));
  normalized_house_code text;
  saved_house_id bigint;
  current_period text := to_char(now(), 'YYYY-MM');
begin
  if requested_house_id is null then
    if not (public.has_menu_permission('arrears', 'create') or public.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')) then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not (public.has_menu_permission('arrears', 'update') or public.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')) then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  if normalized_block_code !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'Kode blok hanya boleh berisi 1 sampai 10 huruf atau angka.';
  end if;
  if normalized_house_number !~ '^[A-Z0-9][A-Z0-9/-]{0,19}$' then
    raise exception 'Nomor rumah tidak valid.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    if exists (select 1 from public.houses where house_code = normalized_house_code) then
      raise exception 'Rumah dengan kode % sudah terdaftar.', normalized_house_code;
    end if;

    insert into public.houses (
      block_code,
      house_number,
      house_code,
      occupancy_status,
      owner_phone,
      is_active
    ) values (
      normalized_block_code,
      normalized_house_number,
      normalized_house_code,
      normalized_occupancy,
      case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end,
      true
    )
    returning id into saved_house_id;

    insert into public.warga (
      house_id,
      head_name
    ) values (
      saved_house_id,
      normalized_head_name
    );

    insert into public.house_claim_codes (
      house_id,
      claim_code
    ) values (
      saved_house_id,
      public.generate_random_claim_code()
    )
    on conflict (house_id) do update set claim_code = excluded.claim_code;

    insert into public.bills (house_id, fund_id, period_key, amount_due, status, notes)
    select saved_house_id, f.id, current_period, coalesce(f.default_dues_amount, 0), 'UNPAID', 'Tagihan iuran periode berjalan saat rumah didaftarkan'
    from public.finance_funds f
    where f.is_active and f.type = 'REGULAR'
    on conflict (fund_id, house_id, period_key) do nothing;
  else
    if exists (
      select 1
      from public.houses
      where house_code = normalized_house_code
        and id <> requested_house_id
    ) then
      raise exception 'Rumah dengan kode % sudah digunakan.', normalized_house_code;
    end if;

    update public.houses
    set block_code = normalized_block_code,
        house_number = normalized_house_number,
        house_code = normalized_house_code,
        occupancy_status = normalized_occupancy,
        owner_phone = case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end
    where id = requested_house_id;

    update public.warga
    set head_name = normalized_head_name
    where house_id = requested_house_id;

    saved_house_id := requested_house_id;
  end if;

  return saved_house_id;
end;
$$;
grant execute on function public.save_house_record(bigint, text, text, text, text, text) to authenticated;

-- 5. Update get_warga_profile & update_warga_profile (dev & public)
-- dev
create or replace function dev.get_warga_profile()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  result_payload jsonb;
begin
  if not dev.has_menu_permission('profile', 'view') then
    raise exception 'Anda tidak memiliki akses ke profil warga.';
  end if;

  select jsonb_build_object(
    'username', u.username,
    'fullName', u.full_name,
    'houseCode', h.house_code,
    'blockCode', h.block_code,
    'houseNumber', h.house_number,
    'headName', w.head_name,
    'occupancyStatus', h.occupancy_status,
    'ownerPhone', h.owner_phone,
    'ktpVerified', coalesce(w.ktp_verified, false),
    'kkVerified', coalesce(w.kk_verified, false),
    'phone', app_private.decrypt_phone(w.id),
    'phoneMasked', pii.phone_masked,
    'createdAt', u.created_at
  )
  into result_payload
  from dev.users u
  join dev.warga w on w.id = u.warga_id
  join dev.houses h on h.id = w.house_id
  left join dev.warga_pii pii on pii.warga_id = w.id
  where u.id = auth.uid()
    and u.is_active;

  if result_payload is null then
    raise exception 'Data profil rumah warga tidak ditemukan.';
  end if;

  return result_payload;
end;
$$;
grant execute on function dev.get_warga_profile() to authenticated;

create or replace function dev.update_warga_profile(
  requested_full_name text,
  requested_head_name text,
  requested_occupancy_status text,
  requested_phone text default null,
  requested_owner_phone text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_full_name text := trim(coalesce(requested_full_name, ''));
  normalized_head_name text := trim(coalesce(requested_head_name, ''));
  normalized_occupancy text := trim(coalesce(requested_occupancy_status, 'OWNER_OCCUPIED'));
  target_warga_id bigint;
  target_house_id bigint;
begin
  if not dev.has_menu_permission('profile', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah profil.';
  end if;

  if normalized_full_name = '' or length(normalized_full_name) > 120 then
    raise exception 'Nama lengkap akun wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status kepemilikan tidak valid.';
  end if;

  select u.warga_id, w.house_id
  into target_warga_id, target_house_id
  from dev.users u
  join dev.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if target_warga_id is null then
    raise exception 'Data warga Anda tidak ditemukan.';
  end if;

  update dev.users
  set full_name = normalized_full_name,
      updated_at = now()
  where id = auth.uid();

  update dev.warga
  set head_name = normalized_head_name
  where id = target_warga_id;

  update dev.houses
  set occupancy_status = normalized_occupancy,
      owner_phone = case when normalized_occupancy = 'RENTED' then nullif(trim(coalesce(requested_owner_phone, '')), '') else null end
  where id = target_house_id;

  if requested_phone is not null then
    perform app_private.save_warga_phone(target_warga_id, requested_phone);
  end if;
end;
$$;
grant execute on function dev.update_warga_profile(text, text, text, text, text) to authenticated;

-- public
create or replace function public.get_warga_profile()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  result_payload jsonb;
begin
  if not public.has_menu_permission('profile', 'view') then
    raise exception 'Anda tidak memiliki akses ke profil warga.';
  end if;

  select jsonb_build_object(
    'username', u.username,
    'fullName', u.full_name,
    'houseCode', h.house_code,
    'blockCode', h.block_code,
    'houseNumber', h.house_number,
    'headName', w.head_name,
    'occupancyStatus', h.occupancy_status,
    'ownerPhone', h.owner_phone,
    'ktpVerified', coalesce(w.ktp_verified, false),
    'kkVerified', coalesce(w.kk_verified, false),
    'phone', app_private.decrypt_phone(w.id),
    'phoneMasked', pii.phone_masked,
    'createdAt', u.created_at
  )
  into result_payload
  from public.users u
  join public.warga w on w.id = u.warga_id
  join public.houses h on h.id = w.house_id
  left join public.warga_pii pii on pii.warga_id = w.id
  where u.id = auth.uid()
    and u.is_active;

  if result_payload is null then
    raise exception 'Data profil rumah warga tidak ditemukan.';
  end if;

  return result_payload;
end;
$$;
grant execute on function public.get_warga_profile() to authenticated;

create or replace function public.update_warga_profile(
  requested_full_name text,
  requested_head_name text,
  requested_occupancy_status text,
  requested_phone text default null,
  requested_owner_phone text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_full_name text := trim(coalesce(requested_full_name, ''));
  normalized_head_name text := trim(coalesce(requested_head_name, ''));
  normalized_occupancy text := trim(coalesce(requested_occupancy_status, 'OWNER_OCCUPIED'));
  target_warga_id bigint;
  target_house_id bigint;
begin
  if not public.has_menu_permission('profile', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah profil.';
  end if;

  if normalized_full_name = '' or length(normalized_full_name) > 120 then
    raise exception 'Nama lengkap akun wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status kepemilikan tidak valid.';
  end if;

  select u.warga_id, w.house_id
  into target_warga_id, target_house_id
  from public.users u
  join public.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if target_warga_id is null then
    raise exception 'Data warga Anda tidak ditemukan.';
  end if;

  update public.users
  set full_name = normalized_full_name,
      updated_at = now()
  where id = auth.uid();

  update public.warga
  set head_name = normalized_head_name
  where id = target_warga_id;

  update public.houses
  set occupancy_status = normalized_occupancy,
      owner_phone = case when normalized_occupancy = 'RENTED' then nullif(trim(coalesce(requested_owner_phone, '')), '') else null end
  where id = target_house_id;

  if requested_phone is not null then
    perform app_private.save_warga_phone(target_warga_id, requested_phone);
  end if;
end;
$$;
grant execute on function public.update_warga_profile(text, text, text, text, text) to authenticated;

-- 6. Reload schema cache Supabase / PostgREST
notify pgrst, 'reload schema';
notify pgrst, 'reload config';
