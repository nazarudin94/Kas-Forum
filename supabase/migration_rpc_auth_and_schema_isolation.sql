-- =========================================================================
-- MIGRASI: RPC Functions untuk Aktivasi Warga, Pengelolaan Pengguna (RBAC),
--          dan Isolasi Schema dev & public (Bypass Edge Function Dependency)
-- =========================================================================
-- Skrip ini memastikan saat di local (VITE_SUPABASE_SCHEMA=dev), semua proses
-- aktivasi akun dan manajemen user berjalan 100% pada schema dev.
-- Saat di production (VITE_SUPABASE_SCHEMA=public), semua berjalan pada schema public.
-- =========================================================================

create extension if not exists pgcrypto with schema extensions;

-- =========================================================================
-- 0. Perbaikan Nilai NULL pada auth.users (Cegah GoTrue Scan Error)
-- =========================================================================
update auth.users
set 
  confirmation_token = coalesce(confirmation_token, ''),
  recovery_token = coalesce(recovery_token, ''),
  email_change_token_new = coalesce(email_change_token_new, ''),
  email_change = coalesce(email_change, ''),
  email_change_token_current = coalesce(email_change_token_current, ''),
  phone_change = coalesce(phone_change, ''),
  phone_change_token = coalesce(phone_change_token, ''),
  reauthentication_token = coalesce(reauthentication_token, ''),
  is_sso_user = coalesce(is_sso_user, false),
  email_change_confirm_status = coalesce(email_change_confirm_status, 0);

-- =========================================================================
-- 1. admin_save_warga_pii_phone (dev & public)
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
  perform app_private.upsert_encrypted_phone(target_warga_id, requested_phone);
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
  perform app_private.upsert_encrypted_phone(target_warga_id, requested_phone);
end;
$$;

grant execute on function dev.admin_save_warga_pii_phone(bigint, text) to anon, authenticated, service_role;
grant execute on function public.admin_save_warga_pii_phone(bigint, text) to anon, authenticated, service_role;

-- =========================================================================
-- 2. claim_warga_account (dev)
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

  -- 1. Cek rumah di schema dev
  select id, house_code, is_active into target_house
  from dev.houses
  where id = requested_house_id;

  if target_house.id is null or not target_house.is_active then
    raise exception 'Data rumah tidak ditemukan atau tidak aktif.';
  end if;

  -- 2. Cek kode klaim di schema dev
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

  -- 3. Cek warga di schema dev
  select id into target_warga
  from dev.warga
  where house_id = target_house.id;

  if target_warga.id is null then
    raise exception 'Data warga untuk rumah ini belum tersedia.';
  end if;

  -- 4. Cek role WARGA di schema dev
  select id into target_role
  from dev.roles
  where role_key = 'WARGA';

  if target_role.id is null then
    raise exception 'Role WARGA tidak ditemukan di sistem.';
  end if;

  login_username := target_house.house_code;
  auth_email := lower(login_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

  -- 5. Cek apakah user profil sudah ada di dev.users
  select id, username into existing_user
  from dev.users
  where warga_id = target_warga.id;

  if existing_user.id is not null then
    login_username := existing_user.username;
    auth_email := lower(login_username) || '@auth.kaskita.invalid';

    -- Update auth.users password
    update auth.users
    set encrypted_password = pwd_hash,
        email_confirmed_at = coalesce(email_confirmed_at, now()),
        updated_at = now()
    where id = existing_user.id;

    -- Update dev.users
    update dev.users
    set full_name = clean_full_name,
        is_active = true,
        must_change_password = false,
        updated_at = now()
    where id = existing_user.id;
  else
    -- Cek apakah akun auth sudah ada berdasarkan email
    select id into new_auth_user_id
    from auth.users
    where lower(email) = auth_email;

    if new_auth_user_id is not null then
      update auth.users
      set encrypted_password = pwd_hash,
          email_confirmed_at = coalesce(email_confirmed_at, now()),
          updated_at = now()
      where id = new_auth_user_id;
    else
      new_auth_user_id := gen_random_uuid();
      insert into auth.users (
        instance_id,
        id,
        aud,
        role,
        email,
        encrypted_password,
        email_confirmed_at,
        raw_app_meta_data,
        raw_user_meta_data,
        is_super_admin,
        created_at,
        updated_at,
        confirmation_token,
        recovery_token,
        email_change_token_new,
        email_change,
        email_change_token_current,
        phone_change,
        phone_change_token,
        reauthentication_token,
        is_sso_user,
        email_change_confirm_status
      ) values (
        '00000000-0000-0000-0000-000000000000',
        new_auth_user_id,
        'authenticated',
        'authenticated',
        auth_email,
        pwd_hash,
        now(),
        '{"provider":"email","providers":["email"]}'::jsonb,
        '{}'::jsonb,
        false,
        now(),
        now(),
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        false,
        0
      );

      begin
        insert into auth.identities (
          id,
          user_id,
          identity_data,
          provider,
          provider_id,
          last_sign_in_at,
          created_at,
          updated_at
        ) values (
          new_auth_user_id::text,
          new_auth_user_id,
          jsonb_build_object('sub', new_auth_user_id::text, 'email', auth_email),
          'email',
          new_auth_user_id::text,
          now(),
          now(),
          now()
        );
      exception when others then
        null;
      end;
    end if;

    insert into dev.users (
      id,
      username,
      full_name,
      role_id,
      warga_id,
      is_active,
      must_change_password
    ) values (
      new_auth_user_id,
      login_username,
      clean_full_name,
      target_role.id,
      target_warga.id,
      true,
      false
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

  -- 6. Update nama kepala keluarga pada warga (dev)
  update dev.warga
  set head_name = clean_full_name
  where id = target_warga.id;

  -- 7. Simpan nomor telepon terenkripsi
  perform app_private.upsert_encrypted_phone(target_warga.id, clean_phone);

  -- 8. Update status hunian & kontak pemilik di rumah (dev)
  update dev.houses
  set occupancy_status = clean_status,
      owner_phone = case when clean_status = 'RENTED' then clean_owner_phone else null end
  where id = target_house.id;

  -- 9. Hapus kode klaim yang sudah digunakan (dev)
  delete from dev.house_claim_codes
  where house_id = target_house.id;

  return jsonb_build_object(
    'username', login_username,
    'houseCode', target_house.house_code,
    'message', 'Akun warga berhasil diaktifkan.'
  );
end;
$$;

-- =========================================================================
-- 3. claim_warga_account (public)
-- =========================================================================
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

  -- 1. Cek rumah di schema public
  select id, house_code, is_active into target_house
  from public.houses
  where id = requested_house_id;

  if target_house.id is null or not target_house.is_active then
    raise exception 'Data rumah tidak ditemukan atau tidak aktif.';
  end if;

  -- 2. Cek kode klaim di schema public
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

  -- 3. Cek warga di schema public
  select id into target_warga
  from public.warga
  where house_id = target_house.id;

  if target_warga.id is null then
    raise exception 'Data warga untuk rumah ini belum tersedia.';
  end if;

  -- 4. Cek role WARGA di schema public
  select id into target_role
  from public.roles
  where role_key = 'WARGA';

  if target_role.id is null then
    raise exception 'Role WARGA tidak ditemukan di sistem.';
  end if;

  login_username := target_house.house_code;
  auth_email := lower(login_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

  -- 5. Cek apakah user profil sudah ada di public.users
  select id, username into existing_user
  from public.users
  where warga_id = target_warga.id;

  if existing_user.id is not null then
    login_username := existing_user.username;
    auth_email := lower(login_username) || '@auth.kaskita.invalid';

    -- Update auth.users password
    update auth.users
    set encrypted_password = pwd_hash,
        email_confirmed_at = coalesce(email_confirmed_at, now()),
        updated_at = now()
    where id = existing_user.id;

    -- Update public.users
    update public.users
    set full_name = clean_full_name,
        is_active = true,
        must_change_password = false,
        updated_at = now()
    where id = existing_user.id;
  else
    -- Cek apakah akun auth sudah ada berdasarkan email
    select id into new_auth_user_id
    from auth.users
    where lower(email) = auth_email;

    if new_auth_user_id is not null then
      update auth.users
      set encrypted_password = pwd_hash,
          email_confirmed_at = coalesce(email_confirmed_at, now()),
          updated_at = now()
      where id = new_auth_user_id;
    else
      new_auth_user_id := gen_random_uuid();
      insert into auth.users (
        instance_id,
        id,
        aud,
        role,
        email,
        encrypted_password,
        email_confirmed_at,
        raw_app_meta_data,
        raw_user_meta_data,
        is_super_admin,
        created_at,
        updated_at,
        confirmation_token,
        recovery_token,
        email_change_token_new,
        email_change,
        email_change_token_current,
        phone_change,
        phone_change_token,
        reauthentication_token,
        is_sso_user,
        email_change_confirm_status
      ) values (
        '00000000-0000-0000-0000-000000000000',
        new_auth_user_id,
        'authenticated',
        'authenticated',
        auth_email,
        pwd_hash,
        now(),
        '{"provider":"email","providers":["email"]}'::jsonb,
        '{}'::jsonb,
        false,
        now(),
        now(),
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        false,
        0
      );

      begin
        insert into auth.identities (
          id,
          user_id,
          identity_data,
          provider,
          provider_id,
          last_sign_in_at,
          created_at,
          updated_at
        ) values (
          new_auth_user_id::text,
          new_auth_user_id,
          jsonb_build_object('sub', new_auth_user_id::text, 'email', auth_email),
          'email',
          new_auth_user_id::text,
          now(),
          now(),
          now()
        );
      exception when others then
        null;
      end;
    end if;

    insert into public.users (
      id,
      username,
      full_name,
      role_id,
      warga_id,
      is_active,
      must_change_password
    ) values (
      new_auth_user_id,
      login_username,
      clean_full_name,
      target_role.id,
      target_warga.id,
      true,
      false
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

  -- 6. Update nama kepala keluarga pada warga (public)
  update public.warga
  set head_name = clean_full_name
  where id = target_warga.id;

  -- 7. Simpan nomor telepon terenkripsi
  perform app_private.upsert_encrypted_phone(target_warga.id, clean_phone);

  -- 8. Update status hunian & kontak pemilik di rumah (public)
  update public.houses
  set occupancy_status = clean_status,
      owner_phone = case when clean_status = 'RENTED' then clean_owner_phone else null end
  where id = target_house.id;

  -- 9. Hapus kode klaim yang sudah digunakan (public)
  delete from public.house_claim_codes
  where house_id = target_house.id;

  return jsonb_build_object(
    'username', login_username,
    'houseCode', target_house.house_code,
    'message', 'Akun warga berhasil diaktifkan.'
  );
end;
$$;

grant execute on function dev.claim_warga_account to anon, authenticated, service_role;
grant execute on function public.claim_warga_account to anon, authenticated, service_role;

-- =========================================================================
-- 4. admin_create_user (dev & public)
-- =========================================================================
create or replace function dev.admin_create_user(
  requested_username text,
  requested_full_name text,
  requested_password text,
  requested_role_id bigint,
  requested_warga_id bigint default null,
  requested_is_active boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_username text;
  clean_full_name text;
  target_role record;
  target_warga record;
  existing_account record;
  new_auth_user_id uuid;
  auth_email text;
  pwd_hash text;
begin
  if not (dev.has_menu_permission('rbac', 'create') or dev.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk menambah pengguna.';
  end if;

  clean_username := trim(coalesce(requested_username, ''));
  if clean_username !~ '^[A-Za-z0-9._-]{1,30}$' then
    raise exception 'Username hanya boleh berisi huruf, angka, titik, garis bawah, atau tanda hubung (maksimal 30 karakter).';
  end if;

  clean_full_name := trim(coalesce(requested_full_name, ''));
  if clean_full_name = '' or length(clean_full_name) > 120 then
    raise exception 'Nama lengkap wajib diisi dan maksimal 120 karakter.';
  end if;

  if requested_password is null or length(requested_password) < 6 or length(requested_password) > 72 then
    raise exception 'Password harus minimal 6 karakter.';
  end if;

  select id, role_key into target_role from dev.roles where id = requested_role_id;
  if target_role.id is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  if target_role.role_key = 'WARGA' then
    if requested_warga_id is null then
      raise exception 'Role WARGA harus terhubung ke data warga.';
    end if;

    select id into target_warga from dev.warga where id = requested_warga_id;
    if target_warga.id is null then
      raise exception 'Data warga tidak ditemukan.';
    end if;

    select id into existing_account from dev.users where warga_id = requested_warga_id;
    if existing_account.id is not null then
      raise exception 'Data warga tersebut sudah terhubung ke akun lain.';
    end if;
  else
    if requested_warga_id is not null then
      raise exception 'Role selain WARGA tidak boleh memiliki data warga.';
    end if;
  end if;

  if exists (select 1 from dev.users where lower(username) = lower(clean_username)) then
    raise exception 'Username % sudah digunakan.', clean_username;
  end if;

  auth_email := lower(clean_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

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
      instance_id,
      id,
      aud,
      role,
      email,
      encrypted_password,
      email_confirmed_at,
      raw_app_meta_data,
      raw_user_meta_data,
      is_super_admin,
      created_at,
      updated_at,
      confirmation_token,
      recovery_token,
      email_change_token_new,
      email_change,
      email_change_token_current,
      phone_change,
      phone_change_token,
      reauthentication_token,
      is_sso_user,
      email_change_confirm_status
    ) values (
      '00000000-0000-0000-0000-000000000000',
      new_auth_user_id,
      'authenticated',
      'authenticated',
      auth_email,
      pwd_hash,
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      '{}'::jsonb,
      false,
      now(),
      now(),
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      false,
      0
    );

    begin
      insert into auth.identities (
        id,
        user_id,
        identity_data,
        provider,
        provider_id,
        last_sign_in_at,
        created_at,
        updated_at
      ) values (
        new_auth_user_id::text,
        new_auth_user_id,
        jsonb_build_object('sub', new_auth_user_id::text, 'email', auth_email),
        'email',
        new_auth_user_id::text,
        now(),
        now(),
        now()
      );
    exception when others then
      null;
    end;
  end if;

  insert into dev.users (
    id,
    username,
    full_name,
    role_id,
    warga_id,
    is_active,
    must_change_password
  ) values (
    new_auth_user_id,
    clean_username,
    clean_full_name,
    target_role.id,
    requested_warga_id,
    coalesce(requested_is_active, true),
    true
  );

  return jsonb_build_object(
    'id', new_auth_user_id,
    'username', clean_username,
    'fullName', clean_full_name,
    'message', 'Pengguna berhasil dibuat.'
  );
end;
$$;

create or replace function public.admin_create_user(
  requested_username text,
  requested_full_name text,
  requested_password text,
  requested_role_id bigint,
  requested_warga_id bigint default null,
  requested_is_active boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_username text;
  clean_full_name text;
  target_role record;
  target_warga record;
  existing_account record;
  new_auth_user_id uuid;
  auth_email text;
  pwd_hash text;
begin
  if not (public.has_menu_permission('rbac', 'create') or public.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk menambah pengguna.';
  end if;

  clean_username := trim(coalesce(requested_username, ''));
  if clean_username !~ '^[A-Za-z0-9._-]{1,30}$' then
    raise exception 'Username hanya boleh berisi huruf, angka, titik, garis bawah, atau tanda hubung (maksimal 30 karakter).';
  end if;

  clean_full_name := trim(coalesce(requested_full_name, ''));
  if clean_full_name = '' or length(clean_full_name) > 120 then
    raise exception 'Nama lengkap wajib diisi dan maksimal 120 karakter.';
  end if;

  if requested_password is null or length(requested_password) < 6 or length(requested_password) > 72 then
    raise exception 'Password harus minimal 6 karakter.';
  end if;

  select id, role_key into target_role from public.roles where id = requested_role_id;
  if target_role.id is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  if target_role.role_key = 'WARGA' then
    if requested_warga_id is null then
      raise exception 'Role WARGA harus terhubung ke data warga.';
    end if;

    select id into target_warga from public.warga where id = requested_warga_id;
    if target_warga.id is null then
      raise exception 'Data warga tidak ditemukan.';
    end if;

    select id into existing_account from public.users where warga_id = requested_warga_id;
    if existing_account.id is not null then
      raise exception 'Data warga tersebut sudah terhubung ke akun lain.';
    end if;
  else
    if requested_warga_id is not null then
      raise exception 'Role selain WARGA tidak boleh memiliki data warga.';
    end if;
  end if;

  if exists (select 1 from public.users where lower(username) = lower(clean_username)) then
    raise exception 'Username % sudah digunakan.', clean_username;
  end if;

  auth_email := lower(clean_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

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
      instance_id,
      id,
      aud,
      role,
      email,
      encrypted_password,
      email_confirmed_at,
      raw_app_meta_data,
      raw_user_meta_data,
      is_super_admin,
      created_at,
      updated_at,
      confirmation_token,
      recovery_token,
      email_change_token_new,
      email_change,
      email_change_token_current,
      phone_change,
      phone_change_token,
      reauthentication_token,
      is_sso_user,
      email_change_confirm_status
    ) values (
      '00000000-0000-0000-0000-000000000000',
      new_auth_user_id,
      'authenticated',
      'authenticated',
      auth_email,
      pwd_hash,
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      '{}'::jsonb,
      false,
      now(),
      now(),
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      false,
      0
    );

    begin
      insert into auth.identities (
        id,
        user_id,
        identity_data,
        provider,
        provider_id,
        last_sign_in_at,
        created_at,
        updated_at
      ) values (
        new_auth_user_id::text,
        new_auth_user_id,
        jsonb_build_object('sub', new_auth_user_id::text, 'email', auth_email),
        'email',
        new_auth_user_id::text,
        now(),
        now(),
        now()
      );
    exception when others then
      null;
    end;
  end if;

  insert into public.users (
    id,
    username,
    full_name,
    role_id,
    warga_id,
    is_active,
    must_change_password
  ) values (
    new_auth_user_id,
    clean_username,
    clean_full_name,
    target_role.id,
    requested_warga_id,
    coalesce(requested_is_active, true),
    true
  );

  return jsonb_build_object(
    'id', new_auth_user_id,
    'username', clean_username,
    'fullName', clean_full_name,
    'message', 'Pengguna berhasil dibuat.'
  );
end;
$$;

grant execute on function dev.admin_create_user to authenticated, service_role;
grant execute on function public.admin_create_user to authenticated, service_role;

-- =========================================================================
-- 5. admin_update_user (dev & public)
-- =========================================================================
create or replace function dev.admin_update_user(
  requested_user_id uuid,
  requested_username text,
  requested_full_name text,
  requested_role_id bigint,
  requested_warga_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_username text;
  clean_full_name text;
  target_role record;
  target_warga record;
  existing_user record;
  conflicting_user record;
  auth_email text;
begin
  if not (dev.has_menu_permission('rbac', 'update') or dev.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data pengguna.';
  end if;

  select id, username, role_id, is_active into existing_user
  from dev.users
  where id = requested_user_id;

  if existing_user.id is null then
    raise exception 'Pengguna tidak ditemukan.';
  end if;

  clean_username := trim(coalesce(requested_username, ''));
  if clean_username !~ '^[A-Za-z0-9._-]{1,30}$' then
    raise exception 'Username hanya boleh berisi huruf, angka, titik, garis bawah, atau tanda hubung (maksimal 30 karakter).';
  end if;

  clean_full_name := trim(coalesce(requested_full_name, ''));
  if clean_full_name = '' or length(clean_full_name) > 120 then
    raise exception 'Nama lengkap wajib diisi dan maksimal 120 karakter.';
  end if;

  select id, role_key into target_role from dev.roles where id = requested_role_id;
  if target_role.id is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  if target_role.role_key = 'WARGA' then
    if requested_warga_id is null then
      raise exception 'Role WARGA harus terhubung ke data warga.';
    end if;

    select id into target_warga from dev.warga where id = requested_warga_id;
    if target_warga.id is null then
      raise exception 'Data warga tidak ditemukan.';
    end if;

    select id into conflicting_user
    from dev.users
    where warga_id = requested_warga_id and id <> requested_user_id;

    if conflicting_user.id is not null then
      raise exception 'Data warga tersebut sudah terhubung ke akun lain.';
    end if;
  else
    if requested_warga_id is not null then
      raise exception 'Role selain WARGA tidak boleh memiliki data warga.';
    end if;
  end if;

  if lower(existing_user.username) <> lower(clean_username) then
    if exists (select 1 from dev.users where lower(username) = lower(clean_username) and id <> requested_user_id) then
      raise exception 'Username % sudah digunakan.', clean_username;
    end if;

    auth_email := lower(clean_username) || '@auth.kaskita.invalid';
    update auth.users
    set email = auth_email,
        updated_at = now()
    where id = requested_user_id;
  end if;

  update dev.users
  set username = clean_username,
      full_name = clean_full_name,
      role_id = target_role.id,
      warga_id = requested_warga_id,
      updated_at = now()
  where id = requested_user_id;

  return jsonb_build_object('message', 'Data pengguna berhasil diperbarui.');
end;
$$;

create or replace function public.admin_update_user(
  requested_user_id uuid,
  requested_username text,
  requested_full_name text,
  requested_role_id bigint,
  requested_warga_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean_username text;
  clean_full_name text;
  target_role record;
  target_warga record;
  existing_user record;
  conflicting_user record;
  auth_email text;
begin
  if not (public.has_menu_permission('rbac', 'update') or public.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data pengguna.';
  end if;

  select id, username, role_id, is_active into existing_user
  from public.users
  where id = requested_user_id;

  if existing_user.id is null then
    raise exception 'Pengguna tidak ditemukan.';
  end if;

  clean_username := trim(coalesce(requested_username, ''));
  if clean_username !~ '^[A-Za-z0-9._-]{1,30}$' then
    raise exception 'Username hanya boleh berisi huruf, angka, titik, garis bawah, atau tanda hubung (maksimal 30 karakter).';
  end if;

  clean_full_name := trim(coalesce(requested_full_name, ''));
  if clean_full_name = '' or length(clean_full_name) > 120 then
    raise exception 'Nama lengkap wajib diisi dan maksimal 120 karakter.';
  end if;

  select id, role_key into target_role from public.roles where id = requested_role_id;
  if target_role.id is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  if target_role.role_key = 'WARGA' then
    if requested_warga_id is null then
      raise exception 'Role WARGA harus terhubung ke data warga.';
    end if;

    select id into target_warga from public.warga where id = requested_warga_id;
    if target_warga.id is null then
      raise exception 'Data warga tidak ditemukan.';
    end if;

    select id into conflicting_user
    from public.users
    where warga_id = requested_warga_id and id <> requested_user_id;

    if conflicting_user.id is not null then
      raise exception 'Data warga tersebut sudah terhubung ke akun lain.';
    end if;
  else
    if requested_warga_id is not null then
      raise exception 'Role selain WARGA tidak boleh memiliki data warga.';
    end if;
  end if;

  if lower(existing_user.username) <> lower(clean_username) then
    if exists (select 1 from public.users where lower(username) = lower(clean_username) and id <> requested_user_id) then
      raise exception 'Username % sudah digunakan.', clean_username;
    end if;

    auth_email := lower(clean_username) || '@auth.kaskita.invalid';
    update auth.users
    set email = auth_email,
        updated_at = now()
    where id = requested_user_id;
  end if;

  update public.users
  set username = clean_username,
      full_name = clean_full_name,
      role_id = target_role.id,
      warga_id = requested_warga_id,
      updated_at = now()
  where id = requested_user_id;

  return jsonb_build_object('message', 'Data pengguna berhasil diperbarui.');
end;
$$;

grant execute on function dev.admin_update_user to authenticated, service_role;
grant execute on function public.admin_update_user to authenticated, service_role;

-- =========================================================================
-- 6. admin_reset_warga_password (dev & public)
-- =========================================================================
create or replace function dev.admin_reset_warga_password(
  requested_user_id uuid,
  requested_new_password text default 'warga123'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user record;
  pwd_hash text;
begin
  if not (dev.has_menu_permission('income', 'create') or dev.current_user_role() in ('ADMIN', 'BENDAHARA')) then
    raise exception 'Anda tidak memiliki akses untuk mereset password warga.';
  end if;

  select u.id, u.username, r.role_key into target_user
  from dev.users u
  join dev.roles r on r.id = u.role_id
  where u.id = requested_user_id;

  if target_user.id is null then
    raise exception 'Pengguna tidak ditemukan.';
  end if;

  if target_user.role_key <> 'WARGA' then
    raise exception 'Reset password cepat hanya diizinkan untuk akun warga.';
  end if;

  pwd_hash := extensions.crypt(coalesce(requested_new_password, 'warga123'), extensions.gen_salt('bf'));

  update auth.users
  set encrypted_password = pwd_hash,
      updated_at = now()
  where id = requested_user_id;

  update dev.users
  set must_change_password = true,
      updated_at = now()
  where id = requested_user_id;

  return jsonb_build_object('message', 'Password berhasil direset.');
end;
$$;

create or replace function public.admin_reset_warga_password(
  requested_user_id uuid,
  requested_new_password text default 'warga123'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user record;
  pwd_hash text;
begin
  if not (public.has_menu_permission('income', 'create') or public.current_user_role() in ('ADMIN', 'BENDAHARA')) then
    raise exception 'Anda tidak memiliki akses untuk mereset password warga.';
  end if;

  select u.id, u.username, r.role_key into target_user
  from public.users u
  join public.roles r on r.id = u.role_id
  where u.id = requested_user_id;

  if target_user.id is null then
    raise exception 'Pengguna tidak ditemukan.';
  end if;

  if target_user.role_key <> 'WARGA' then
    raise exception 'Reset password cepat hanya diizinkan untuk akun warga.';
  end if;

  pwd_hash := extensions.crypt(coalesce(requested_new_password, 'warga123'), extensions.gen_salt('bf'));

  update auth.users
  set encrypted_password = pwd_hash,
      updated_at = now()
  where id = requested_user_id;

  update public.users
  set must_change_password = true,
      updated_at = now()
  where id = requested_user_id;

  return jsonb_build_object('message', 'Password berhasil direset.');
end;
$$;

revoke all on function dev.admin_reset_warga_password(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.admin_reset_warga_password(uuid, text) from public, anon, authenticated, service_role;

-- =========================================================================
-- 7. get_claimable_houses (Hanya rumah yang belum aktif akunnya)
-- =========================================================================
create or replace function dev.get_claimable_houses()
returns table (
  house_id bigint,
  house_code text,
  block_code text,
  house_number text,
  has_account boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select h.id as house_id,
         h.house_code,
         h.block_code,
         h.house_number,
         false as has_account
  from dev.houses h
  join dev.house_claim_codes cc on cc.house_id = h.id
  where h.is_active
    and not dev.house_has_user_account(h.id)
  order by h.house_code asc
$$;

create or replace function public.get_claimable_houses()
returns table (
  house_id bigint,
  house_code text,
  block_code text,
  house_number text,
  has_account boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select h.id as house_id,
         h.house_code,
         h.block_code,
         h.house_number,
         false as has_account
  from public.houses h
  join public.house_claim_codes cc on cc.house_id = h.id
  where h.is_active
    and not public.house_has_user_account(h.id)
  order by h.house_code asc
$$;

grant execute on function dev.get_claimable_houses() to anon, authenticated, service_role;
grant execute on function public.get_claimable_houses() to anon, authenticated, service_role;

-- =========================================================================
-- 8. Reload PostgREST Cache
-- =========================================================================
notify pgrst, 'reload schema';
notify pgrst, 'reload config';
