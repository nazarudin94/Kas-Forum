do $$
declare
  target_schema text;
begin
  for target_schema in
    select schema_name
    from (values ('public'), ('dev')) schemas(schema_name)
    where to_regclass(format('%I.houses', schema_name)) is not null
      and to_regclass(format('%I.warga', schema_name)) is not null
  loop
    execute format('alter table %I.houses add column if not exists owner_phone text', target_schema);
    execute format('alter table %I.houses drop constraint if exists houses_occupancy_status_check', target_schema);
    execute format(
      'alter table %I.houses add constraint houses_occupancy_status_check check (occupancy_status in (''OWNER_OCCUPIED'', ''RENTED'', ''VACANT''))',
      target_schema
    );
    execute format('alter table %I.warga add column if not exists ktp_verified boolean not null default false', target_schema);
    execute format('alter table %I.warga add column if not exists kk_verified boolean not null default false', target_schema);
    execute format('alter table %I.warga add column if not exists ktp_verified_at timestamptz default null', target_schema);
    execute format('alter table %I.warga add column if not exists kk_verified_at timestamptz default null', target_schema);
  end loop;
end $$;

do $$
declare
  target_schema text;
begin
  for target_schema in
    select schema_name
    from (values ('public'), ('dev')) schemas(schema_name)
    where to_regclass(format('%I.users', schema_name)) is not null
      and to_regclass(format('%I.houses', schema_name)) is not null
  loop
    execute format(
      'alter table %I.users add column if not exists resident_type text not null default ''STAFF''',
      target_schema
    );
    execute format(
      'alter table %I.users add column if not exists house_id bigint',
      target_schema
    );
    execute format(
      'revoke insert, update, delete on %I.users from anon, authenticated',
      target_schema
    );
    execute format(
      'update %I.users set resident_type = ''OWNER'' where warga_id is not null',
      target_schema
    );

    if not exists (
      select 1
      from pg_constraint
      where conrelid = to_regclass(format('%I.users', target_schema))
        and conname = 'users_resident_type_check'
    ) then
      execute format(
        'alter table %I.users add constraint users_resident_type_check check (resident_type in (''STAFF'', ''OWNER'', ''TENANT''))',
        target_schema
      );
    end if;

    execute format('alter table %I.users drop constraint if exists users_house_id_fkey', target_schema);
    execute format(
      'alter table %I.users add constraint users_house_id_fkey foreign key (house_id) references %I.houses(id) on delete restrict',
      target_schema,
      target_schema
    );
  end loop;
end $$;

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

create or replace function public.validate_user_role_profile()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  role_name text;
begin
  select role_key into role_name
  from public.roles
  where id = new.role_id;

  if role_name is null then
    raise exception 'Peran pengguna tidak ditemukan.';
  end if;

  if role_name = 'WARGA' then
    if new.warga_id is not null and new.house_id is null then
      new.resident_type := 'OWNER';
    elsif new.warga_id is null and new.house_id is not null then
      new.resident_type := 'TENANT';
    else
      raise exception 'Akun WARGA harus terhubung ke profil pemilik atau rumah penyewa.';
    end if;
  else
    if new.warga_id is not null or new.house_id is not null then
      raise exception 'Akun pengurus tidak boleh terhubung ke profil warga atau rumah.';
    end if;
    new.resident_type := 'STAFF';
  end if;

  return new;
end;
$$;

drop trigger if exists users_role_profile_guard on public.users;
create trigger users_role_profile_guard
before insert or update of role_id, warga_id, house_id, resident_type on public.users
for each row execute function public.validate_user_role_profile();

create or replace function public.guard_active_tenant_house_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.occupancy_status <> 'RENTED' or not new.is_active)
    and exists (
      select 1
      from public.users
      where house_id = new.id
        and resident_type = 'TENANT'
        and is_active
    ) then
    raise exception 'Nonaktifkan akun penyewa sebelum menonaktifkan rumah atau mengubah status hunian.';
  end if;
  return new;
end;
$$;

drop trigger if exists houses_active_tenant_status_guard on public.houses;
create trigger houses_active_tenant_status_guard
before update of occupancy_status, is_active on public.houses
for each row execute function public.guard_active_tenant_house_status();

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
  if target_schema not in ('public', 'dev') then
    raise exception 'Schema tidak valid.';
  end if;

  execute format('select phone_encrypted from %I.warga_pii where warga_id = $1', target_schema)
  into enc_bytes
  using target_warga_id;
  if enc_bytes is null then
    return null;
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';
  return extensions.pgp_sym_decrypt(enc_bytes, enc_key);
end;
$$;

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
begin
  if target_schema not in ('public', 'dev') then
    raise exception 'Schema tidak valid.';
  end if;

  if normalized_phone is null then
    execute format('delete from %I.warga_pii where warga_id = $1', target_schema)
    using target_warga_id;
    return;
  end if;
  if normalized_phone !~ '^[0-9+() -]{6,30}$' then
    raise exception 'Format nomor telepon/WhatsApp tidak valid (6–30 digit).';
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';
  enc_val := extensions.pgp_sym_encrypt(normalized_phone, enc_key, 'cipher-algo=aes256');

  execute format(
    'insert into %I.warga_pii (warga_id, phone_encrypted, phone_masked, updated_at) values ($1, $2, $3, now()) on conflict (warga_id) do update set phone_encrypted = excluded.phone_encrypted, phone_masked = excluded.phone_masked, updated_at = now()',
    target_schema
  )
  using target_warga_id, enc_val, app_private.mask_phone(normalized_phone);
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
  can_view_arrears boolean;
begin
  if target_schema = 'dev' then
    select dev.has_menu_permission('arrears', 'view') into can_view_arrears;
  elsif target_schema = 'public' then
    select public.has_menu_permission('arrears', 'view') into can_view_arrears;
  else
    raise exception 'Schema tidak valid.';
  end if;
  if not coalesce(can_view_arrears, false) then
    return null;
  end if;

  execute format('select phone_masked from %I.warga_pii where warga_id = $1', target_schema)
  into masked
  using target_warga_id;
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
  can_view_arrears boolean;
begin
  if target_schema = 'dev' then
    select dev.has_menu_permission('arrears', 'view') into can_view_arrears;
  elsif target_schema = 'public' then
    select public.has_menu_permission('arrears', 'view') into can_view_arrears;
  else
    raise exception 'Schema tidak valid.';
  end if;
  if not coalesce(can_view_arrears, false) then
    return null;
  end if;

  return app_private.decrypt_phone_schema(target_schema, target_warga_id);
end;
$$;

revoke all on function app_private.decrypt_phone_schema(text, bigint) from public, anon, authenticated;
revoke all on function app_private.upsert_encrypted_phone_schema(text, bigint, text) from public, anon, authenticated;
grant execute on function app_private.get_warga_phone_masked_schema(text, bigint) to authenticated;
grant execute on function app_private.get_warga_phone_for_manager_schema(text, bigint) to authenticated;

create or replace function public.get_house_owner_phone_for_manager(target_house_id bigint)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select h.owner_phone
  from public.houses h
  where h.id = target_house_id
    and public.has_menu_permission('arrears', 'view');
$$;

grant execute on function public.get_house_owner_phone_for_manager(bigint) to authenticated;
revoke all on function public.get_house_owner_phone_for_manager(bigint) from public, anon;

create or replace function public.current_warga_house_id()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(u.house_id, w.house_id)
  from public.users u
  left join public.warga w on w.id = u.warga_id
  where u.id = (select auth.uid())
    and u.is_active
    and u.resident_type in ('OWNER', 'TENANT');
$$;

create or replace function public.sync_resident_bills()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  resident_house_id bigint;
  current_period text := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM');
begin
  if not public.has_menu_permission('bills', 'view') then
    return;
  end if;

  resident_house_id := public.current_warga_house_id();
  if resident_house_id is null then
    return;
  end if;

  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         resident_house_id,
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

  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         resident_house_id,
         coalesce(to_char(f.start_date, 'YYYY-MM'), current_period),
         f.amount_per_house,
         coalesce(f.end_date, f.start_date)
  from public.finance_funds f
  where f.status = 'ACTIVE'
    and f.type = 'EVENT'
    and f.amount_per_house > 0
    and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
    and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    and not exists (
      select 1
      from public.bills b
      where b.fund_id = f.id
        and b.house_id = resident_house_id
    )
  on conflict (fund_id, house_id, period_key) do nothing;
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
    'residentType', u.resident_type,
    'houseCode', h.house_code,
    'blockCode', h.block_code,
    'houseNumber', h.house_number,
    'headName', case when u.resident_type = 'TENANT' then u.full_name else w.head_name end,
    'occupancyStatus', case when u.resident_type = 'TENANT' then 'RENTED' else h.occupancy_status end,
    'ownerPhone', case when u.resident_type = 'TENANT' then null else h.owner_phone end,
    'ktpVerified', case when u.resident_type = 'TENANT' then false else coalesce(w.ktp_verified, false) end,
    'kkVerified', case when u.resident_type = 'TENANT' then false else coalesce(w.kk_verified, false) end,
    'phone', case when u.resident_type = 'TENANT' then null else app_private.decrypt_phone_schema('public', w.id) end,
    'phoneMasked', case when u.resident_type = 'TENANT' then null else pii.phone_masked end,
    'createdAt', u.created_at
  )
  into result_payload
  from public.users u
  left join public.warga w on w.id = u.warga_id
  join public.houses h on h.id = coalesce(u.house_id, w.house_id)
  left join public.warga_pii pii on pii.warga_id = w.id
  where u.id = auth.uid()
    and u.is_active
    and u.resident_type in ('OWNER', 'TENANT');

  if result_payload is null then
    raise exception 'Data profil rumah warga tidak ditemukan.';
  end if;

  return result_payload;
end;
$$;

drop function if exists public.update_warga_profile(text, text, text, text);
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
  normalized_occupancy text := upper(trim(coalesce(requested_occupancy_status, 'OWNER_OCCUPIED')));
  current_resident_type text;
  target_warga_id bigint;
  target_house_id bigint;
begin
  if not public.has_menu_permission('profile', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah profil.';
  end if;
  if normalized_full_name = '' or length(normalized_full_name) > 120 then
    raise exception 'Nama lengkap akun wajib diisi (maksimal 120 karakter).';
  end if;

  select u.resident_type, u.warga_id, coalesce(u.house_id, w.house_id)
  into current_resident_type, target_warga_id, target_house_id
  from public.users u
  left join public.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if current_resident_type is null or target_house_id is null then
    raise exception 'Data warga Anda tidak ditemukan.';
  end if;

  if current_resident_type = 'TENANT' then
    update public.users
    set full_name = normalized_full_name,
        updated_at = now()
    where id = auth.uid();
    return;
  end if;

  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi (maksimal 120 karakter).';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid.';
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
      owner_phone = case
        when normalized_occupancy = 'RENTED' then nullif(trim(coalesce(requested_owner_phone, '')), '')
        else null
      end
  where id = target_house_id;

  if requested_phone is not null then
    perform app_private.upsert_encrypted_phone_schema('public', target_warga_id, requested_phone);
  end if;
end;
$$;

grant execute on function public.current_warga_house_id() to authenticated;
grant execute on function public.sync_resident_bills() to authenticated;
grant execute on function public.get_warga_profile() to authenticated;
grant execute on function public.update_warga_profile(text, text, text, text, text) to authenticated;
revoke all on function public.current_warga_house_id() from public;
revoke all on function public.sync_resident_bills() from public;
revoke all on function public.get_warga_profile() from public;
revoke all on function public.update_warga_profile(text, text, text, text, text) from public;

do $$
begin
  if to_regclass('dev.users') is null or to_regclass('dev.houses') is null then
    return;
  end if;

  execute replace(
    pg_get_functiondef('public.validate_user_role_profile()'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.current_warga_house_id()'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.sync_resident_bills()'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.guard_active_tenant_house_status()'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.get_house_owner_phone_for_manager(bigint)'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.get_warga_profile()'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    replace(
      pg_get_functiondef('public.update_warga_profile(text,text,text,text,text)'::regprocedure),
      'public.',
      'dev.'
    ),
    'app_private.upsert_encrypted_phone_schema(''public''',
    'app_private.upsert_encrypted_phone_schema(''dev'''
  );
  execute replace(
    pg_get_functiondef('public.get_warga_profile()'::regprocedure),
    'app_private.decrypt_phone_schema(''public''',
    'app_private.decrypt_phone_schema(''dev'''
  );

  execute 'drop trigger if exists users_role_profile_guard on dev.users';
  execute 'create trigger users_role_profile_guard before insert or update of role_id, warga_id, house_id, resident_type on dev.users for each row execute function dev.validate_user_role_profile()';
  execute 'drop trigger if exists houses_active_tenant_status_guard on dev.houses';
  execute 'create trigger houses_active_tenant_status_guard before update of occupancy_status, is_active on dev.houses for each row execute function dev.guard_active_tenant_house_status()';
  execute 'grant execute on function dev.current_warga_house_id() to authenticated';
  execute 'grant execute on function dev.sync_resident_bills() to authenticated';
  execute 'grant execute on function dev.get_house_owner_phone_for_manager(bigint) to authenticated';
  execute 'grant execute on function dev.get_warga_profile() to authenticated';
  execute 'grant execute on function dev.update_warga_profile(text, text, text, text, text) to authenticated';
  execute 'revoke all on function dev.current_warga_house_id() from public';
  execute 'revoke all on function dev.sync_resident_bills() from public';
  execute 'revoke all on function dev.get_house_owner_phone_for_manager(bigint) from public, anon';
  execute 'revoke all on function dev.get_warga_profile() from public';
  execute 'revoke all on function dev.update_warga_profile(text, text, text, text, text) from public';

  execute $view$
    create or replace view dev.v_house_arrears with (security_invoker = false) as
    select h.id as house_id,
           h.house_code,
           h.block_code,
           h.house_number,
           h.is_active,
           h.occupancy_status,
           dev.get_house_owner_phone_for_manager(h.id) as owner_phone,
           w.id as warga_id,
           w.head_name,
           coalesce(w.ktp_verified, false) as ktp_verified,
           coalesce(w.kk_verified, false) as kk_verified,
           app_private.get_warga_phone_masked_schema('dev', w.id) as phone_masked,
           app_private.get_warga_phone_for_manager_schema('dev', w.id) as phone,
           cc.claim_code,
           exists (
             select 1 from dev.users u
             where u.warga_id = w.id and u.is_active
           ) as has_account,
           count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
           coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
    from dev.houses h
    join dev.warga w on w.house_id = h.id
    left join dev.house_claim_codes cc on cc.house_id = h.id
    left join dev.bills b on b.house_id = h.id
    where dev.has_menu_permission('arrears', 'view')
    group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
             h.occupancy_status, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code
  $view$;
  execute 'grant select on dev.v_house_arrears to authenticated';
end $$;

drop view if exists public.v_house_arrears cascade;
create or replace view public.v_house_arrears with (security_invoker = false) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       public.get_house_owner_phone_for_manager(h.id) as owner_phone,
       w.id as warga_id,
       w.head_name,
       coalesce(w.ktp_verified, false) as ktp_verified,
       coalesce(w.kk_verified, false) as kk_verified,
       app_private.get_warga_phone_masked_schema('public', w.id) as phone_masked,
       app_private.get_warga_phone_for_manager_schema('public', w.id) as phone,
       cc.claim_code,
       public.house_has_user_account(h.id) as has_account,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from public.houses h
join public.warga w on w.house_id = h.id
left join public.house_claim_codes cc on cc.house_id = h.id
left join public.bills b on b.house_id = h.id
where public.has_menu_permission('arrears', 'view')
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code;

grant select on public.v_house_arrears to authenticated;
revoke select on public.houses from public, anon, authenticated;
revoke select (owner_phone) on public.houses from public, anon, authenticated;
grant select (id, block_code, house_number, house_code, is_active, created_at, occupancy_status)
on public.houses to authenticated;

do $$
begin
  if to_regclass('dev.houses') is null then
    return;
  end if;
  execute 'revoke select on dev.houses from public, anon, authenticated';
  execute 'revoke select (owner_phone) on dev.houses from public, anon, authenticated';
  execute 'grant select (id, block_code, house_number, house_code, is_active, created_at, occupancy_status) on dev.houses to authenticated';
end $$;

notify pgrst, 'reload schema';
