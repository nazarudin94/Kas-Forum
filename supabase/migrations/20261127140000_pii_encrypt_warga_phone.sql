-- Migration: Perlindungan PII (UU PDP) untuk Nomor HP Warga
-- 1. Skema terisolasi app_private untuk kunci enkripsi (tidak diekspos ke API publik/authenticated)
-- 2. Tabel terisolasi public.warga_pii menyimpan nomor HP terenkripsi AES-256 + versi masking
-- 3. Migrasi data lama (jika ada) & hapus kolom plaintext public.warga.phone
-- 4. Update RPC get_warga_profile, update_warga_profile, dan admin_save_warga_pii_phone
-- Dibuat: 2026-11-27

create extension if not exists pgcrypto with schema extensions;

-- ─── 1. Skema privat penyimpanan kunci enkripsi PII ──────────────────────────
create schema if not exists app_private;
revoke all on schema app_private from public, anon, authenticated;

create table if not exists app_private.pii_keys (
  key_name text primary key,
  secret_key text not null,
  created_at timestamptz not null default now()
);
revoke all on all tables in schema app_private from public, anon, authenticated;

insert into app_private.pii_keys (key_name, secret_key)
values ('warga_phone_aes256', encode(extensions.gen_random_bytes(32), 'hex'))
on conflict (key_name) do nothing;

-- ─── 2. Tabel terisolasi warga_pii (0 akses langsung dari PostgREST) ─────────
create table if not exists public.warga_pii (
  warga_id bigint primary key references public.warga(id) on delete cascade,
  phone_encrypted bytea not null,
  phone_masked text not null,
  updated_at timestamptz not null default now()
);

alter table public.warga_pii enable row level security;
revoke all on public.warga_pii from public, anon, authenticated;

-- Helper masking nomor telepon (contoh: 081234567890 -> 0812****7890)
create or replace function app_private.mask_phone(raw_phone text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  digits text := regexp_replace(coalesce(raw_phone, ''), '[^0-9+]', '', 'g');
  len integer := length(digits);
begin
  if len <= 4 then
    return repeat('*', len);
  elsif len <= 7 then
    return substr(digits, 1, 2) || repeat('*', len - 4) || substr(digits, len - 1, 2);
  else
    return substr(digits, 1, 4) || repeat('*', greatest(len - 7, 4)) || substr(digits, len - 2, 3);
  end if;
end;
$$;

-- Helper internal simpan/hapus nomor HP terenkripsi AES-256
create or replace function app_private.upsert_encrypted_phone(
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
begin
  if normalized_phone is null then
    delete from public.warga_pii where warga_id = target_warga_id;
    return;
  end if;

  if normalized_phone !~ '^[0-9+() -]{6,30}$' then
    raise exception 'Format nomor telepon/WhatsApp tidak valid (6–30 digit).';
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';

  insert into public.warga_pii (warga_id, phone_encrypted, phone_masked, updated_at)
  values (
    target_warga_id,
    extensions.pgp_sym_encrypt(normalized_phone, enc_key, 'cipher-algo=aes256'),
    app_private.mask_phone(normalized_phone),
    now()
  )
  on conflict (warga_id) do update
  set phone_encrypted = excluded.phone_encrypted,
      phone_masked = excluded.phone_masked,
      updated_at = now();
end;
$$;

-- Helper dekripsi hanya untuk pemilik data sendiri
create or replace function app_private.decrypt_phone(target_warga_id bigint)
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
  select phone_encrypted into enc_bytes
  from public.warga_pii
  where warga_id = target_warga_id;

  if enc_bytes is null then
    return null;
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';

  return extensions.pgp_sym_decrypt(enc_bytes, enc_key);
end;
$$;

revoke all on all functions in schema app_private from public, anon, authenticated;

-- ─── 3. Migrasi data lama (jika ada) & hapus kolom plaintext warga.phone ─────
do $$
declare
  rec record;
begin
  if exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'warga'
      and column_name = 'phone'
  ) then
    for rec in execute 'select id, phone from public.warga where phone is not null and trim(phone) <> '''''
    loop
      perform app_private.upsert_encrypted_phone(rec.id, rec.phone);
    end loop;

    alter table public.warga drop column phone;
  end if;
end;
$$;

-- ─── 4. RPC internal khusus service_role (dipakai Edge Function aktivasi) ────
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
  perform app_private.upsert_encrypted_phone(target_warga_id, requested_phone);
end;
$$;

revoke all on function public.admin_save_warga_pii_phone(bigint, text) from public, anon, authenticated;
grant execute on function public.admin_save_warga_pii_phone(bigint, text) to service_role;

-- ─── 5. Perbarui get_warga_profile & update_warga_profile ────────────────────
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

create or replace function public.update_warga_profile(
  requested_full_name text,
  requested_head_name text,
  requested_occupancy_status text,
  requested_phone text default null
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

  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED') then
    raise exception 'Status hunian tidak valid.';
  end if;

  select u.warga_id, w.house_id
  into target_warga_id, target_house_id
  from public.users u
  join public.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if target_warga_id is null or target_house_id is null then
    raise exception 'Data warga tidak ditemukan untuk akun ini.';
  end if;

  -- Enkripsi AES-256 (atau hapus dari warga_pii bila dikosongkan)
  perform app_private.upsert_encrypted_phone(target_warga_id, requested_phone);

  update public.users
  set full_name = normalized_full_name,
      updated_at = now()
  where id = auth.uid();

  update public.warga
  set head_name = normalized_head_name
  where id = target_warga_id;

  update public.houses
  set occupancy_status = normalized_occupancy
  where id = target_house_id;
end;
$$;

grant execute on function public.get_warga_profile() to authenticated;
grant execute on function public.update_warga_profile(text, text, text, text) to authenticated;

revoke all on function public.get_warga_profile() from public;
revoke all on function public.update_warga_profile(text, text, text, text) from public;
