-- =========================================================================
-- ISOLASI PENUH SCHEMA PUBLIC (PROD) & DEV (LOCAL)
-- =========================================================================
-- Memperbaiki seluruh celah lintas-schema:
-- 1. Isolasi tabel & fungsi enkripsi nomor HP (public.warga_pii vs dev.warga_pii)
--    Sebelumnya app_private.* hardcoded ke public.warga_pii sehingga input no HP
--    di public terbaca di dev (dan input di dev menimpa public.warga_pii).
-- 2. Pastikan View v_house_arrears & v_ronda_schedules di dev hanya membaca dev.*,
--    dan di public hanya membaca public.*.
-- 3. Pastikan RPC save_house_record, get_warga_profile, update_warga_profile,
--    claim_warga_account, dan admin_save_warga_pii_phone terisolasi per schema.
-- 4. Pastikan trigger validasi di public.users dan dev.users mengarah ke schema masing-masing,
--    dan bersihkan jika ada trigger liar pada auth.users.
-- =========================================================================

create extension if not exists pgcrypto with schema extensions;

-- =========================================================================
-- 0. Pastikan Tabel dev.warga_pii Tersedia & Terpisah dari public.warga_pii
-- =========================================================================
create table if not exists dev.warga_pii (
  warga_id bigint primary key references dev.warga(id) on delete cascade,
  phone_encrypted bytea not null,
  phone_masked text not null,
  updated_at timestamptz not null default now()
);

alter table dev.warga_pii enable row level security;
revoke all on dev.warga_pii from public, anon, authenticated;

-- Pastikan trigger pada public.users & dev.users mengarah ke schema masing-masing
drop trigger if exists users_role_profile_guard on public.users;
create trigger users_role_profile_guard
before insert or update of role_id, warga_id on public.users
for each row execute function public.validate_user_role_profile();

drop trigger if exists users_role_profile_guard on dev.users;
create trigger users_role_profile_guard
before insert or update of role_id, warga_id on dev.users
for each row execute function dev.validate_user_role_profile();

-- Hapus trigger custom pada auth.users (jika pernah dibuat manual seperti on_auth_user_created)
do $$
declare
  trig record;
begin
  for trig in
    select tgname
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'auth'
      and c.relname = 'users'
      and not t.tgisinternal
  loop
    execute format('drop trigger if exists %I on auth.users;', trig.tgname);
    raise notice 'Menghapus trigger custom pada auth.users: %', trig.tgname;
  end loop;
end $$;

-- =========================================================================
-- 1. Fungsi PII Terisolasi Berdasarkan Schema ('public' vs 'dev')
-- =========================================================================
create or replace function app_private.upsert_encrypted_phone_schema(
  target_schema text,
  target_warga_id bigint,
  requested_phone text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_phone text := nullif(trim(coalesce(requested_phone, '')), '');
  enc_key text;
  enc_val bytea;
  masked_val text;
begin
  if target_schema not in ('public', 'dev') then
    raise exception 'Schema tidak valid: %', target_schema;
  end if;

  if normalized_phone is null then
    if target_schema = 'dev' then
      delete from dev.warga_pii where warga_id = target_warga_id;
    else
      delete from public.warga_pii where warga_id = target_warga_id;
    end if;
    return;
  end if;

  if normalized_phone !~ '^[0-9+() -]{6,30}$' then
    raise exception 'Format nomor telepon/WhatsApp tidak valid (6–30 digit).';
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';

  enc_val := extensions.pgp_sym_encrypt(normalized_phone, enc_key, 'cipher-algo=aes256');
  masked_val := app_private.mask_phone(normalized_phone);

  if target_schema = 'dev' then
    insert into dev.warga_pii (warga_id, phone_encrypted, phone_masked, updated_at)
    values (target_warga_id, enc_val, masked_val, now())
    on conflict (warga_id) do update
      set phone_encrypted = excluded.phone_encrypted,
          phone_masked = excluded.phone_masked,
          updated_at = now();
  else
    insert into public.warga_pii (warga_id, phone_encrypted, phone_masked, updated_at)
    values (target_warga_id, enc_val, masked_val, now())
    on conflict (warga_id) do update
      set phone_encrypted = excluded.phone_encrypted,
          phone_masked = excluded.phone_masked,
          updated_at = now();
  end if;
end;
$$;

create or replace function app_private.decrypt_phone_schema(
  target_schema text,
  target_warga_id bigint
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  enc_bytes bytea;
  enc_key text;
begin
  if target_schema = 'dev' then
    select phone_encrypted into enc_bytes from dev.warga_pii where warga_id = target_warga_id;
  else
    select phone_encrypted into enc_bytes from public.warga_pii where warga_id = target_warga_id;
  end if;

  if enc_bytes is null then
    return null;
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';

  return extensions.pgp_sym_decrypt(enc_bytes, enc_key);
end;
$$;

create or replace function app_private.get_warga_phone_masked_schema(
  target_schema text,
  target_warga_id bigint
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  masked text;
begin
  if auth.uid() is null then
    return null;
  end if;

  if target_schema = 'dev' then
    select phone_masked into masked from dev.warga_pii where warga_id = target_warga_id;
  else
    select phone_masked into masked from public.warga_pii where warga_id = target_warga_id;
  end if;

  return masked;
end;
$$;

create or replace function app_private.get_warga_phone_for_manager_schema(
  target_schema text,
  target_warga_id bigint
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
  caller_warga_id bigint;
  has_arrears_access boolean;
begin
  if caller_user_id is null then
    return null;
  end if;

  if target_schema = 'dev' then
    select warga_id into caller_warga_id
    from dev.users
    where id = caller_user_id and is_active;

    if caller_warga_id = target_warga_id then
      return app_private.decrypt_phone_schema('dev', target_warga_id);
    end if;

    select dev.has_menu_permission('arrears', 'view') into has_arrears_access;
    if not coalesce(has_arrears_access, false) then
      return null;
    end if;

    return app_private.decrypt_phone_schema('dev', target_warga_id);
  else
    select warga_id into caller_warga_id
    from public.users
    where id = caller_user_id and is_active;

    if caller_warga_id = target_warga_id then
      return app_private.decrypt_phone_schema('public', target_warga_id);
    end if;

    select public.has_menu_permission('arrears', 'view') into has_arrears_access;
    if not coalesce(has_arrears_access, false) then
      return null;
    end if;

    return app_private.decrypt_phone_schema('public', target_warga_id);
  end if;
end;
$$;

revoke all on function app_private.upsert_encrypted_phone_schema(text, bigint, text) from public, anon, authenticated;
revoke all on function app_private.decrypt_phone_schema(text, bigint) from public, anon, authenticated;
grant execute on function app_private.get_warga_phone_masked_schema(text, bigint) to authenticated;
grant execute on function app_private.get_warga_phone_for_manager_schema(text, bigint) to authenticated;

-- =========================================================================
-- 2. Perbarui Views di dev & public agar Membaca PII Schema Masing-masing
-- =========================================================================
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
       app_private.get_warga_phone_masked_schema('dev', w.id) as phone_masked,
       app_private.get_warga_phone_for_manager_schema('dev', w.id) as phone,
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
       app_private.get_warga_phone_masked_schema('public', w.id) as phone_masked,
       app_private.get_warga_phone_for_manager_schema('public', w.id) as phone,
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

create or replace view dev.v_ronda_schedules as
select
  rs.id,
  rs.day_key,
  rs.day_label,
  rs.house_id,
  h.house_code,
  h.block_code,
  h.house_number,
  h.is_active as house_is_active,
  w.head_name,
  app_private.get_warga_phone_masked_schema('dev', w.id) as phone_masked,
  app_private.get_warga_phone_for_manager_schema('dev', w.id) as phone,
  rs.notes,
  rs.created_at,
  case rs.day_key
    when 'SENIN' then 1
    when 'SELASA' then 2
    when 'RABU' then 3
    when 'KAMIS' then 4
    when 'JUMAT' then 5
    when 'SABTU' then 6
    when 'MINGGU' then 7
    else 8
  end as sort_order
from dev.ronda_schedules rs
join dev.houses h on h.id = rs.house_id
left join dev.warga w on w.house_id = h.id;

grant select on dev.v_ronda_schedules to authenticated;

create or replace view public.v_ronda_schedules as
select
  rs.id,
  rs.day_key,
  rs.day_label,
  rs.house_id,
  h.house_code,
  h.block_code,
  h.house_number,
  h.is_active as house_is_active,
  w.head_name,
  app_private.get_warga_phone_masked_schema('public', w.id) as phone_masked,
  app_private.get_warga_phone_for_manager_schema('public', w.id) as phone,
  rs.notes,
  rs.created_at,
  case rs.day_key
    when 'SENIN' then 1
    when 'SELASA' then 2
    when 'RABU' then 3
    when 'KAMIS' then 4
    when 'JUMAT' then 5
    when 'SABTU' then 6
    when 'MINGGU' then 7
    else 8
  end as sort_order
from public.ronda_schedules rs
join public.houses h on h.id = rs.house_id
left join public.warga w on w.house_id = h.id;

grant select on public.v_ronda_schedules to authenticated;

-- =========================================================================
-- 3. Perbarui RPC PII, Profil Warga, Simpan Rumah, dan Aktivasi (dev & public)
-- =========================================================================
create or replace function dev.admin_save_warga_pii_phone(
  target_warga_id bigint,
  requested_phone text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.upsert_encrypted_phone_schema('dev', target_warga_id, requested_phone);
end;
$$;

create or replace function public.admin_save_warga_pii_phone(
  target_warga_id bigint,
  requested_phone text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.upsert_encrypted_phone_schema('public', target_warga_id, requested_phone);
end;
$$;

grant execute on function dev.admin_save_warga_pii_phone(bigint, text) to anon, authenticated, service_role;
grant execute on function public.admin_save_warga_pii_phone(bigint, text) to anon, authenticated, service_role;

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
    'phone', app_private.decrypt_phone_schema('dev', w.id),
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
    'phone', app_private.decrypt_phone_schema('public', w.id),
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

  perform app_private.upsert_encrypted_phone_schema('dev', target_warga_id, requested_phone);
end;
$$;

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

  perform app_private.upsert_encrypted_phone_schema('public', target_warga_id, requested_phone);
end;
$$;

grant execute on function dev.get_warga_profile() to authenticated;
grant execute on function public.get_warga_profile() to authenticated;
grant execute on function dev.update_warga_profile(text, text, text, text, text) to authenticated;
grant execute on function public.update_warga_profile(text, text, text, text, text) to authenticated;

-- =========================================================================
-- 4. save_house_record Terisolasi Penuh (dev & public)
-- =========================================================================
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
  if length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga maksimal 120 karakter.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    if exists (select 1 from dev.houses where house_code = normalized_house_code) then
      raise exception 'Rumah dengan kode % sudah terdaftar.', normalized_house_code;
    end if;

    insert into dev.houses (block_code, house_number, house_code, occupancy_status, owner_phone, is_active)
    values (
      normalized_block_code,
      normalized_house_number,
      normalized_house_code,
      normalized_occupancy,
      case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end,
      true
    )
    returning id into saved_house_id;

    insert into dev.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);

    insert into dev.house_claim_codes (house_id, claim_code)
    values (saved_house_id, dev.generate_random_claim_code())
    on conflict (house_id) do update
      set claim_code = excluded.claim_code,
          failed_attempts = 0,
          locked_until = null,
          updated_at = now();

    insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
    select f.id,
           saved_house_id,
           current_period,
           f.amount_per_house,
           to_date(current_period || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'), 'YYYY-MM-DD')
    from dev.finance_funds f
    where f.status = 'ACTIVE'
      and f.type = 'RECURRING'
      and f.amount_per_house > 0
      and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
      and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    on conflict (fund_id, house_id, period_key) do nothing;
  else
    if exists (select 1 from dev.houses where house_code = normalized_house_code and id <> requested_house_id) then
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
  if length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga maksimal 120 karakter.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    if exists (select 1 from public.houses where house_code = normalized_house_code) then
      raise exception 'Rumah dengan kode % sudah terdaftar.', normalized_house_code;
    end if;

    insert into public.houses (block_code, house_number, house_code, occupancy_status, owner_phone, is_active)
    values (
      normalized_block_code,
      normalized_house_number,
      normalized_house_code,
      normalized_occupancy,
      case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end,
      true
    )
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);

    insert into public.house_claim_codes (house_id, claim_code)
    values (saved_house_id, public.generate_random_claim_code())
    on conflict (house_id) do update
      set claim_code = excluded.claim_code,
          failed_attempts = 0,
          locked_until = null,
          updated_at = now();

    insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
    select f.id,
           saved_house_id,
           current_period,
           f.amount_per_house,
           to_date(current_period || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'), 'YYYY-MM-DD')
    from public.finance_funds f
    where f.status = 'ACTIVE'
      and f.type = 'RECURRING'
      and f.amount_per_house > 0
      and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
      and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    on conflict (fund_id, house_id, period_key) do nothing;
  else
    if exists (select 1 from public.houses where house_code = normalized_house_code and id <> requested_house_id) then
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

grant execute on function dev.save_house_record(bigint, text, text, text, text, text) to authenticated;
grant execute on function public.save_house_record(bigint, text, text, text, text, text) to authenticated;

-- =========================================================================
-- 5. Perbarui claim_warga_account (dev & public) agar memakai PII per-schema
-- =========================================================================
create or replace function dev.claim_warga_account(
  requested_house_id bigint,
  requested_claim_code text,
  requested_full_name text,
  requested_occupancy_status text,
  requested_phone text default null,
  requested_owner_phone text default null,
  requested_password text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_house record;
  target_claim record;
  target_warga record;
  target_role record;
  existing_user record;
  new_auth_user_id uuid;
  login_username text;
  clean_full_name text;
  clean_code text;
  clean_phone text;
  clean_owner_phone text;
  clean_status text;
  auth_email text;
  pwd_hash text;
  next_attempts int;
  lock_time timestamptz;
begin
  if requested_house_id is null or requested_house_id <= 0 then
    raise exception 'Pilih nomor rumah yang valid.';
  end if;

  clean_code := upper(trim(coalesce(requested_claim_code, '')));
  if clean_code !~ '^[A-HJ-NP-Z2-9]{6}$' then
    raise exception 'Kode klaim harus terdiri dari 6 karakter huruf/angka dari pengurus.';
  end if;

  clean_full_name := trim(coalesce(requested_full_name, ''));
  if clean_full_name = '' or length(clean_full_name) > 120 then
    raise exception 'Nama lengkap kepala warga wajib diisi (maksimal 120 karakter).';
  end if;

  clean_status := upper(trim(coalesce(requested_occupancy_status, '')));
  if clean_status not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
  end if;

  clean_owner_phone := nullif(trim(coalesce(requested_owner_phone, '')), '');
  if clean_status = 'RENTED' and clean_owner_phone is null then
    raise exception 'Nomor HP / WhatsApp pemilik rumah yang mengontrakkan wajib diisi.';
  end if;

  clean_phone := nullif(trim(coalesce(requested_phone, '')), '');
  if clean_phone is not null and clean_phone !~ '^[0-9+() -]{6,30}$' then
    raise exception 'Format nomor WhatsApp/telepon tidak valid (6–30 digit).';
  end if;

  if requested_password is null or length(requested_password) < 6 or length(requested_password) > 72 then
    raise exception 'Password harus terdiri dari minimal 6 karakter.';
  end if;

  select id, house_code, is_active into target_house
  from dev.houses
  where id = requested_house_id;

  if target_house.id is null or not target_house.is_active then
    raise exception 'Data rumah tidak ditemukan atau tidak aktif.';
  end if;

  select house_id, claim_code, failed_attempts, locked_until into target_claim
  from dev.house_claim_codes
  where house_id = target_house.id
  for update;

  if target_claim.house_id is null then
    raise exception 'Rumah ini sudah aktif atau belum memiliki kode klaim. Hubungi pengurus blok.';
  end if;

  if target_claim.locked_until is not null and target_claim.locked_until > now() then
    raise exception 'Terlalu banyak percobaan kode salah. Coba lagi dalam 15 menit atau minta kode baru ke pengurus.';
  end if;

  if target_claim.claim_code <> clean_code then
    next_attempts := coalesce(target_claim.failed_attempts, 0) + 1;
    if next_attempts >= 5 then
      lock_time := now() + interval '15 minutes';
    else
      lock_time := null;
    end if;

    update dev.house_claim_codes
    set failed_attempts = next_attempts,
        locked_until = lock_time,
        updated_at = now()
    where house_id = target_house.id;

    raise exception 'Kode klaim tidak sesuai untuk rumah tersebut.';
  end if;

  select id into target_warga from dev.warga where house_id = target_house.id;
  if target_warga.id is null then
    raise exception 'Data warga untuk rumah ini belum tersedia.';
  end if;

  select id into target_role from dev.roles where role_key = 'WARGA';
  if target_role.id is null then
    raise exception 'Role WARGA tidak ditemukan di sistem.';
  end if;

  login_username := target_house.house_code;
  auth_email := lower(login_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

  select id, username into existing_user from dev.users where warga_id = target_warga.id;

  if existing_user.id is not null then
    login_username := existing_user.username;
    update auth.users
    set encrypted_password = pwd_hash,
        email_confirmed_at = coalesce(email_confirmed_at, now()),
        updated_at = now()
    where id = existing_user.id;

    update dev.users
    set full_name = clean_full_name,
        is_active = true,
        must_change_password = false,
        updated_at = now()
    where id = existing_user.id;
  else
    select id into new_auth_user_id from auth.users where lower(email) = auth_email;

    if new_auth_user_id is not null then
      update auth.users
      set encrypted_password = pwd_hash,
          email_confirmed_at = coalesce(email_confirmed_at, now()),
          updated_at = now()
      where id = new_auth_user_id;
    else
      new_auth_user_id := gen_random_uuid();
      insert into auth.users (
        instance_id, id, aud, role, email, encrypted_password,
        email_confirmed_at, raw_app_meta_data, raw_user_meta_data, is_super_admin,
        created_at, updated_at, confirmation_token, recovery_token,
        email_change_token_new, email_change, email_change_token_current,
        phone_change, phone_change_token, reauthentication_token,
        is_sso_user, email_change_confirm_status
      ) values (
        '00000000-0000-0000-0000-000000000000', new_auth_user_id, 'authenticated',
        'authenticated', auth_email, pwd_hash, now(),
        '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, false,
        now(), now(), '', '', '', '', '', '', '', '', false, 0
      );

      begin
        insert into auth.identities (
          id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at
        ) values (
          new_auth_user_id::text, new_auth_user_id,
          jsonb_build_object('sub', new_auth_user_id::text, 'email', auth_email),
          'email', new_auth_user_id::text, now(), now(), now()
        );
      exception when others then
        null;
      end;
    end if;

    insert into dev.users (
      id, username, full_name, role_id, warga_id, is_active, must_change_password
    ) values (
      new_auth_user_id, login_username, clean_full_name,
      target_role.id, target_warga.id, true, false
    )
    on conflict (id) do update set
      username = excluded.username,
      full_name = excluded.full_name,
      role_id = excluded.role_id,
      warga_id = excluded.warga_id,
      is_active = true,
      must_change_password = false,
      updated_at = now();
  end if;

  update dev.warga set head_name = clean_full_name where id = target_warga.id;
  perform app_private.upsert_encrypted_phone_schema('dev', target_warga.id, clean_phone);

  update dev.houses
  set occupancy_status = clean_status,
      owner_phone = case when clean_status = 'RENTED' then clean_owner_phone else null end
  where id = target_house.id;

  delete from dev.house_claim_codes where house_id = target_house.id;

  return jsonb_build_object(
    'username', login_username,
    'houseCode', target_house.house_code,
    'message', 'Akun warga berhasil diaktifkan.'
  );
end;
$$;

create or replace function public.claim_warga_account(
  requested_house_id bigint,
  requested_claim_code text,
  requested_full_name text,
  requested_occupancy_status text,
  requested_phone text default null,
  requested_owner_phone text default null,
  requested_password text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_house record;
  target_claim record;
  target_warga record;
  target_role record;
  existing_user record;
  new_auth_user_id uuid;
  login_username text;
  clean_full_name text;
  clean_code text;
  clean_phone text;
  clean_owner_phone text;
  clean_status text;
  auth_email text;
  pwd_hash text;
  next_attempts int;
  lock_time timestamptz;
begin
  if requested_house_id is null or requested_house_id <= 0 then
    raise exception 'Pilih nomor rumah yang valid.';
  end if;

  clean_code := upper(trim(coalesce(requested_claim_code, '')));
  if clean_code !~ '^[A-HJ-NP-Z2-9]{6}$' then
    raise exception 'Kode klaim harus terdiri dari 6 karakter huruf/angka dari pengurus.';
  end if;

  clean_full_name := trim(coalesce(requested_full_name, ''));
  if clean_full_name = '' or length(clean_full_name) > 120 then
    raise exception 'Nama lengkap kepala warga wajib diisi (maksimal 120 karakter).';
  end if;

  clean_status := upper(trim(coalesce(requested_occupancy_status, '')));
  if clean_status not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
  end if;

  clean_owner_phone := nullif(trim(coalesce(requested_owner_phone, '')), '');
  if clean_status = 'RENTED' and clean_owner_phone is null then
    raise exception 'Nomor HP / WhatsApp pemilik rumah yang mengontrakkan wajib diisi.';
  end if;

  clean_phone := nullif(trim(coalesce(requested_phone, '')), '');
  if clean_phone is not null and clean_phone !~ '^[0-9+() -]{6,30}$' then
    raise exception 'Format nomor WhatsApp/telepon tidak valid (6–30 digit).';
  end if;

  if requested_password is null or length(requested_password) < 6 or length(requested_password) > 72 then
    raise exception 'Password harus terdiri dari minimal 6 karakter.';
  end if;

  select id, house_code, is_active into target_house
  from public.houses
  where id = requested_house_id;

  if target_house.id is null or not target_house.is_active then
    raise exception 'Data rumah tidak ditemukan atau tidak aktif.';
  end if;

  select house_id, claim_code, failed_attempts, locked_until into target_claim
  from public.house_claim_codes
  where house_id = target_house.id
  for update;

  if target_claim.house_id is null then
    raise exception 'Rumah ini sudah aktif atau belum memiliki kode klaim. Hubungi pengurus blok.';
  end if;

  if target_claim.locked_until is not null and target_claim.locked_until > now() then
    raise exception 'Terlalu banyak percobaan kode salah. Coba lagi dalam 15 menit atau minta kode baru ke pengurus.';
  end if;

  if target_claim.claim_code <> clean_code then
    next_attempts := coalesce(target_claim.failed_attempts, 0) + 1;
    if next_attempts >= 5 then
      lock_time := now() + interval '15 minutes';
    else
      lock_time := null;
    end if;

    update public.house_claim_codes
    set failed_attempts = next_attempts,
        locked_until = lock_time,
        updated_at = now()
    where house_id = target_house.id;

    raise exception 'Kode klaim tidak sesuai untuk rumah tersebut.';
  end if;

  select id into target_warga from public.warga where house_id = target_house.id;
  if target_warga.id is null then
    raise exception 'Data warga untuk rumah ini belum tersedia.';
  end if;

  select id into target_role from public.roles where role_key = 'WARGA';
  if target_role.id is null then
    raise exception 'Role WARGA tidak ditemukan di sistem.';
  end if;

  login_username := target_house.house_code;
  auth_email := lower(login_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

  select id, username into existing_user from public.users where warga_id = target_warga.id;

  if existing_user.id is not null then
    login_username := existing_user.username;
    update auth.users
    set encrypted_password = pwd_hash,
        email_confirmed_at = coalesce(email_confirmed_at, now()),
        updated_at = now()
    where id = existing_user.id;

    update public.users
    set full_name = clean_full_name,
        is_active = true,
        must_change_password = false,
        updated_at = now()
    where id = existing_user.id;
  else
    select id into new_auth_user_id from auth.users where lower(email) = auth_email;

    if new_auth_user_id is not null then
      update auth.users
      set encrypted_password = pwd_hash,
          email_confirmed_at = coalesce(email_confirmed_at, now()),
          updated_at = now()
      where id = new_auth_user_id;
    else
      new_auth_user_id := gen_random_uuid();
      insert into auth.users (
        instance_id, id, aud, role, email, encrypted_password,
        email_confirmed_at, raw_app_meta_data, raw_user_meta_data, is_super_admin,
        created_at, updated_at, confirmation_token, recovery_token,
        email_change_token_new, email_change, email_change_token_current,
        phone_change, phone_change_token, reauthentication_token,
        is_sso_user, email_change_confirm_status
      ) values (
        '00000000-0000-0000-0000-000000000000', new_auth_user_id, 'authenticated',
        'authenticated', auth_email, pwd_hash, now(),
        '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, false,
        now(), now(), '', '', '', '', '', '', '', '', false, 0
      );

      begin
        insert into auth.identities (
          id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at
        ) values (
          new_auth_user_id::text, new_auth_user_id,
          jsonb_build_object('sub', new_auth_user_id::text, 'email', auth_email),
          'email', new_auth_user_id::text, now(), now(), now()
        );
      exception when others then
        null;
      end;
    end if;

    insert into public.users (
      id, username, full_name, role_id, warga_id, is_active, must_change_password
    ) values (
      new_auth_user_id, login_username, clean_full_name,
      target_role.id, target_warga.id, true, false
    )
    on conflict (id) do update set
      username = excluded.username,
      full_name = excluded.full_name,
      role_id = excluded.role_id,
      warga_id = excluded.warga_id,
      is_active = true,
      must_change_password = false,
      updated_at = now();
  end if;

  update public.warga set head_name = clean_full_name where id = target_warga.id;
  perform app_private.upsert_encrypted_phone_schema('public', target_warga.id, clean_phone);

  update public.houses
  set occupancy_status = clean_status,
      owner_phone = case when clean_status = 'RENTED' then clean_owner_phone else null end
  where id = target_house.id;

  delete from public.house_claim_codes where house_id = target_house.id;

  return jsonb_build_object(
    'username', login_username,
    'houseCode', target_house.house_code,
    'message', 'Akun warga berhasil diaktifkan.'
  );
end;
$$;

grant execute on function dev.claim_warga_account to anon, authenticated, service_role;
grant execute on function public.claim_warga_account to anon, authenticated, service_role;

notify pgrst, 'reload schema';
notify pgrst, 'reload config';
