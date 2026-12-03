-- ==============================================================================
-- SETUP SCHEMA DEV (Untuk Lingkungan Development / Local)
-- ==============================================================================
-- Skrip ini menyiapkan seluruh tabel, view, fungsi, relasi, RLS, serta data awal
-- ke dalam schema 'dev' agar saat frontend dijalankan secara lokal (localhost),
-- data tidak mengganggu schema 'public' yang digunakan production.
-- ==============================================================================

-- 1. Buat schema dev jika belum ada
create schema if not exists dev;

-- 2. Konfigurasi PostgREST agar mengekspos schema dev ke Data API Supabase
do $$
begin
  execute 'alter role authenticator set pgrst.db_schemas = ''public, dev, storage, graphql_public''';
exception
  when others then
    raise notice 'Lewati alter role authenticator: %', sqlerrm;
end $$;
notify pgrst, 'reload config';

-- 3. Berikan permission ke role Supabase (anon, authenticated, service_role)
grant usage on schema dev to anon, authenticated, service_role;
alter default privileges in schema dev grant all on tables to anon, authenticated, service_role;
alter default privileges in schema dev grant all on routines to anon, authenticated, service_role;
alter default privileges in schema dev grant all on sequences to anon, authenticated, service_role;

-- 4. Duplikasi Struktur Tabel dari public ke dev (LIKE public.<table_name> INCLUDING ALL)
create table if not exists dev.roles (like public.roles including all);
create table if not exists dev.menus (like public.menus including all);
create table if not exists dev.role_menus (like public.role_menus including all);
create table if not exists dev.houses (like public.houses including all);
create table if not exists dev.warga (like public.warga including all);
create table if not exists dev.warga_pii (like public.warga_pii including all);
create table if not exists dev.house_claim_codes (like public.house_claim_codes including all);
create table if not exists dev.users (like public.users including all);
create table if not exists dev.finance_funds (like public.finance_funds including all);
create table if not exists dev.bills (like public.bills including all);
create table if not exists dev.payments (like public.payments including all);
create table if not exists dev.expenses (like public.expenses including all);
create table if not exists dev.ronda_schedules (like public.ronda_schedules including all);
create table if not exists dev.pengurus_members (like public.pengurus_members including all);
create table if not exists dev.resident_documents (like public.resident_documents including all);

-- 4b. Pastikan Kolom Tambahan di Schema dev & public (owner_phone, verifikasi KTP/KK)
do $$
declare
  sch text;
begin
  for sch in select nspname from pg_namespace where nspname in ('dev', 'public')
  loop
    execute format('alter table %I.houses add column if not exists owner_phone text;', sch);
    execute format('alter table %I.houses drop constraint if exists houses_occupancy_status_check;', sch);
    execute format('alter table %I.houses add constraint houses_occupancy_status_check check (occupancy_status in (''OWNER_OCCUPIED'', ''RENTED'', ''VACANT''));', sch);
    execute format('revoke select on %I.houses from public, anon, authenticated;', sch);
    execute format('revoke select (owner_phone) on %I.houses from public, anon, authenticated;', sch);
    execute format('grant select (id, block_code, house_number, house_code, is_active, created_at, occupancy_status) on %I.houses to authenticated;', sch);
    execute format('alter table %I.warga add column if not exists ktp_verified boolean not null default false;', sch);
    execute format('alter table %I.warga add column if not exists kk_verified boolean not null default false;', sch);
    execute format('alter table %I.warga add column if not exists ktp_verified_at timestamptz default null;', sch);
    execute format('alter table %I.warga add column if not exists kk_verified_at timestamptz default null;', sch);
    execute format('alter table %I.users add column if not exists resident_type text not null default ''STAFF'';', sch);
    execute format('alter table %I.users add column if not exists house_id bigint;', sch);
    execute format('revoke insert, update, delete on %I.users from anon, authenticated;', sch);
    execute format('update %I.users set resident_type = ''OWNER'' where warga_id is not null;', sch);
    execute format('alter table %I.users drop constraint if exists users_resident_type_check;', sch);
    execute format('alter table %I.users add constraint users_resident_type_check check (resident_type in (''STAFF'', ''OWNER'', ''TENANT''));', sch);
    execute format('alter table %I.users drop constraint if exists users_house_id_fkey;', sch);
    execute format('alter table %I.users add constraint users_house_id_fkey foreign key (house_id) references %I.houses(id) on delete restrict;', sch, sch);
    execute format($owner_phone$
      create or replace function %I.get_house_owner_phone_for_manager(target_house_id bigint)
      returns text
      language sql
      stable
      security definer
      set search_path = ''
      as $body$
        select h.owner_phone
        from %I.houses h
        where h.id = target_house_id
          and %I.has_menu_permission('arrears', 'view');
      $body$;
    $owner_phone$, sch, sch, sch);
    execute format('grant execute on function %I.get_house_owner_phone_for_manager(bigint) to authenticated;', sch);
    execute format('revoke all on function %I.get_house_owner_phone_for_manager(bigint) from public, anon;', sch);
    execute format($function$
      create or replace function %I.guard_active_tenant_house_status()
      returns trigger
      language plpgsql
      set search_path = ''
      as $body$
      begin
        if (new.occupancy_status <> 'RENTED' or not new.is_active)
          and exists (
            select 1
            from %I.users
            where house_id = new.id
              and resident_type = 'TENANT'
              and is_active
          ) then
          raise exception 'Nonaktifkan akun penyewa sebelum menonaktifkan rumah atau mengubah status hunian.';
        end if;
        return new;
      end;
      $body$;
    $function$, sch, sch);
    execute format('drop trigger if exists houses_active_tenant_status_guard on %I.houses;', sch);
    execute format('create trigger houses_active_tenant_status_guard before update of occupancy_status, is_active on %I.houses for each row execute function %I.guard_active_tenant_house_status();', sch, sch);
  end loop;
end $$;

-- 5. Foreign Key Relasi Antar Tabel di Schema dev
do $$
begin
  -- role_menus -> roles & menus
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_role_menus_role_id_fkey') then
    alter table dev.role_menus add constraint dev_role_menus_role_id_fkey foreign key (role_id) references dev.roles(id) on delete cascade;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_role_menus_menu_id_fkey') then
    alter table dev.role_menus add constraint dev_role_menus_menu_id_fkey foreign key (menu_id) references dev.menus(id) on delete cascade;
  end if;

  -- warga -> houses
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_warga_house_id_fkey') then
    alter table dev.warga add constraint dev_warga_house_id_fkey foreign key (house_id) references dev.houses(id) on delete restrict;
  end if;

  -- warga_pii -> warga
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_warga_pii_warga_id_fkey') then
    alter table dev.warga_pii add constraint dev_warga_pii_warga_id_fkey foreign key (warga_id) references dev.warga(id) on delete cascade;
  end if;

  -- house_claim_codes -> houses
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_house_claim_codes_house_id_fkey') then
    alter table dev.house_claim_codes add constraint dev_house_claim_codes_house_id_fkey foreign key (house_id) references dev.houses(id) on delete cascade;
  end if;

  -- users -> auth.users, roles, warga
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_users_id_fkey') then
    alter table dev.users add constraint dev_users_id_fkey foreign key (id) references auth.users(id) on delete cascade;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_users_role_id_fkey') then
    alter table dev.users add constraint dev_users_role_id_fkey foreign key (role_id) references dev.roles(id);
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_users_warga_id_fkey') then
    alter table dev.users add constraint dev_users_warga_id_fkey foreign key (warga_id) references dev.warga(id) on delete set null;
  end if;

  -- finance_funds -> users
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_finance_funds_created_by_fkey') then
    alter table dev.finance_funds add constraint dev_finance_funds_created_by_fkey foreign key (created_by) references dev.users(id) on delete set null;
  end if;

  -- bills -> finance_funds, houses
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_bills_fund_id_fkey') then
    alter table dev.bills add constraint dev_bills_fund_id_fkey foreign key (fund_id) references dev.finance_funds(id) on delete restrict;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_bills_house_id_fkey') then
    alter table dev.bills add constraint dev_bills_house_id_fkey foreign key (house_id) references dev.houses(id) on delete cascade;
  end if;

  -- payments -> bills, houses, finance_funds, users
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_payments_bill_id_fkey') then
    alter table dev.payments add constraint dev_payments_bill_id_fkey foreign key (bill_id) references dev.bills(id) on delete set null;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_payments_house_id_fkey') then
    alter table dev.payments add constraint dev_payments_house_id_fkey foreign key (house_id) references dev.houses(id) on delete set null;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_payments_fund_id_fkey') then
    alter table dev.payments add constraint dev_payments_fund_id_fkey foreign key (fund_id) references dev.finance_funds(id) on delete restrict;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'payments_submitted_by_fkey') then
    alter table dev.payments drop constraint if exists dev_payments_submitted_by_fkey;
    alter table dev.payments add constraint payments_submitted_by_fkey foreign key (submitted_by) references dev.users(id) on delete restrict;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_payments_verified_by_fkey') then
    alter table dev.payments add constraint dev_payments_verified_by_fkey foreign key (verified_by) references dev.users(id) on delete set null;
  end if;

  -- expenses -> finance_funds, users
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_expenses_fund_id_fkey') then
    alter table dev.expenses add constraint dev_expenses_fund_id_fkey foreign key (fund_id) references dev.finance_funds(id) on delete restrict;
  end if;
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_expenses_created_by_fkey') then
    alter table dev.expenses add constraint dev_expenses_created_by_fkey foreign key (created_by) references dev.users(id) on delete set null;
  end if;

  -- ronda_schedules -> houses
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'dev_ronda_schedules_house_id_fkey') then
    alter table dev.ronda_schedules add constraint dev_ronda_schedules_house_id_fkey foreign key (house_id) references dev.houses(id) on delete cascade;
  end if;
end $$;

-- 6. Trigger Validasi Role User pada dev.users
create or replace function dev.validate_user_role_profile()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  role_name text;
begin
  select role_key into role_name from dev.roles where id = new.role_id;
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

drop trigger if exists users_role_profile_guard on dev.users;
create trigger users_role_profile_guard
before insert or update of role_id, warga_id, house_id, resident_type on dev.users
for each row execute function dev.validate_user_role_profile();

-- 7. Helper Function Permission Check
create or replace function dev.has_menu_permission(target_menu text, target_action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from dev.users u
    join dev.role_menus rm on rm.role_id = u.role_id
    join dev.menus m on m.id = rm.menu_id
    where u.id = (select auth.uid())
      and u.is_active
      and m.menu_key = target_menu
      and (
        case lower(target_action)
          when 'view' then rm.can_view
          when 'create' then rm.can_create
          when 'update' then rm.can_update
          when 'delete' then rm.can_delete
          else false
        end
      )
  );
$$;

grant execute on function dev.has_menu_permission(text, text) to authenticated;

-- 8. Views di Schema dev
create or replace view dev.v_user_menus as
select u.id as user_id,
       m.menu_key,
       m.label,
       m.path,
       m.sort_order,
       coalesce(rm.can_view, false) as can_view,
       coalesce(rm.can_create, false) as can_create,
       coalesce(rm.can_update, false) as can_update,
       coalesce(rm.can_delete, false) as can_delete
from dev.users u
join dev.roles r on r.id = u.role_id
cross join dev.menus m
left join dev.role_menus rm on rm.role_id = r.id and rm.menu_id = m.id;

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
where dev.has_menu_permission('arrears', 'view')
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code;

create or replace view dev.v_verification_log with (security_invoker = true) as
select p.id,
       p.bill_id,
       p.house_id,
       h.house_code,
       p.fund_id,
       f.name as fund_name,
       p.income_source,
       p.amount_paid,
       p.payment_method,
       p.proof_url,
       p.notes,
       p.status,
       p.reject_reason,
       p.created_at,
       p.verified_at,
       u_sub.full_name as submitted_by,
       u_ver.full_name as verifier_name
from dev.payments p
left join dev.houses h on h.id = p.house_id
left join dev.finance_funds f on f.id = p.fund_id
left join dev.users u_sub on u_sub.id = p.submitted_by
left join dev.users u_ver on u_ver.id = p.verified_by
where p.status in ('APPROVED', 'REJECTED');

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
  app_private.get_warga_phone_masked(w.id) as phone_masked,
  app_private.get_warga_phone_for_manager(w.id) as phone,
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

create or replace view dev.v_fund_summary as
select
  f.id as fund_id,
  f.name as fund_name,
  f.type as fund_type,
  f.status as fund_status,
  coalesce((
    select sum(p.amount_paid)
    from dev.payments p
    where p.fund_id = f.id and p.status = 'APPROVED'
  ), 0)::text as total_income,
  coalesce((
    select sum(e.amount)
    from dev.expenses e
    where e.fund_id = f.id and e.status = 'APPROVED'
  ), 0)::text as total_expense,
  (
    coalesce((select sum(p.amount_paid) from dev.payments p where p.fund_id = f.id and p.status = 'APPROVED'), 0)
    - coalesce((select sum(e.amount) from dev.expenses e where e.fund_id = f.id and e.status = 'APPROVED'), 0)
  )::text as current_balance
from dev.finance_funds f;

create or replace view dev.v_public_expenses as
select e.id,
       e.fund_id,
       f.name as fund_name,
       e.title,
       e.description,
       e.amount::text as amount,
       e.expense_date,
       e.proof_url,
       e.status,
       e.created_at
from dev.expenses e
join dev.finance_funds f on f.id = e.fund_id
where e.status = 'APPROVED';

grant select on dev.v_user_menus to authenticated;
grant select on dev.v_fund_summary to anon, authenticated;
grant select on dev.v_public_expenses to anon, authenticated;
grant select on dev.v_house_arrears to authenticated;
grant select on dev.v_verification_log to authenticated;
grant select on dev.v_ronda_schedules to authenticated;

-- 9. RPC Functions untuk Jadwal Ronda di Schema dev
create or replace function dev.save_ronda_entry(
  requested_id bigint default null,
  requested_day_key text default null,
  requested_house_id bigint default null,
  requested_notes text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  allowed boolean;
  day_label_text text;
  result_id bigint;
begin
  select dev.has_menu_permission('ronda', case when requested_id is null then 'create' else 'update' end) into allowed;
  if not coalesce(allowed, false) then
    raise exception 'Tidak memiliki izin untuk menyimpan jadwal ronda.';
  end if;

  if requested_day_key is null or requested_house_id is null then
    raise exception 'Hari ronda dan rumah warga wajib dipilih.';
  end if;

  case requested_day_key
    when 'SENIN' then day_label_text := 'Malam Senin';
    when 'SELASA' then day_label_text := 'Malam Selasa';
    when 'RABU' then day_label_text := 'Malam Rabu';
    when 'KAMIS' then day_label_text := 'Malam Kamis';
    when 'JUMAT' then day_label_text := 'Malam Jumat';
    when 'SABTU' then day_label_text := 'Malam Sabtu';
    when 'MINGGU' then day_label_text := 'Malam Minggu';
    else raise exception 'Hari ronda tidak valid: %', requested_day_key;
  end case;

  if requested_id is not null then
    update dev.ronda_schedules
    set day_key = requested_day_key,
        day_label = day_label_text,
        house_id = requested_house_id,
        notes = requested_notes,
        updated_at = now()
    where id = requested_id
    returning id into result_id;
  else
    insert into dev.ronda_schedules (day_key, day_label, house_id, notes)
    values (requested_day_key, day_label_text, requested_house_id, requested_notes)
    on conflict (day_key, house_id) do update set
      notes = excluded.notes,
      updated_at = now()
    returning id into result_id;
  end if;

  return result_id;
end;
$$;

create or replace function dev.delete_ronda_entry(requested_id bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  allowed boolean;
begin
  select dev.has_menu_permission('ronda', 'delete') into allowed;
  if not coalesce(allowed, false) then
    raise exception 'Tidak memiliki izin untuk menghapus jadwal ronda.';
  end if;

  delete from dev.ronda_schedules where id = requested_id;
  return true;
end;
$$;

grant execute on function dev.save_ronda_entry(bigint, text, bigint, text) to authenticated;
grant execute on function dev.delete_ronda_entry(bigint) to authenticated;

-- 10. Enable Row Level Security (RLS) pada Seluruh Tabel dev
alter table dev.roles enable row level security;
alter table dev.menus enable row level security;
alter table dev.role_menus enable row level security;
alter table dev.houses enable row level security;
alter table dev.warga enable row level security;
alter table dev.warga_pii enable row level security;
alter table dev.house_claim_codes enable row level security;
alter table dev.users enable row level security;
alter table dev.finance_funds enable row level security;
alter table dev.bills enable row level security;
alter table dev.payments enable row level security;
alter table dev.expenses enable row level security;
alter table dev.ronda_schedules enable row level security;
alter table dev.pengurus_members enable row level security;

-- Policies
drop policy if exists "dev_roles_select" on dev.roles;
create policy "dev_roles_select" on dev.roles for select to authenticated using (true);

drop policy if exists "dev_menus_select" on dev.menus;
create policy "dev_menus_select" on dev.menus for select to authenticated using (true);

drop policy if exists "dev_role_menus_select" on dev.role_menus;
create policy "dev_role_menus_select" on dev.role_menus for select to authenticated using (true);

drop policy if exists "dev_role_menus_all" on dev.role_menus;
create policy "dev_role_menus_all" on dev.role_menus for all to authenticated
using (dev.has_menu_permission('role_menu', 'update'))
with check (dev.has_menu_permission('role_menu', 'update'));

drop policy if exists "dev_houses_select" on dev.houses;
create policy "dev_houses_select" on dev.houses for select to authenticated using (true);

drop policy if exists "dev_houses_all" on dev.houses;
create policy "dev_houses_all" on dev.houses for all to authenticated
using (
  dev.has_menu_permission('arrears', 'create')
  or dev.has_menu_permission('arrears', 'update')
  or dev.has_menu_permission('arrears', 'delete')
)
with check (
  dev.has_menu_permission('arrears', 'create')
  or dev.has_menu_permission('arrears', 'update')
  or dev.has_menu_permission('arrears', 'delete')
);

drop policy if exists "dev_warga_select" on dev.warga;
create policy "dev_warga_select" on dev.warga for select to authenticated using (true);

drop policy if exists "dev_claim_codes_select" on dev.house_claim_codes;
create policy "dev_claim_codes_select" on dev.house_claim_codes for select to authenticated
using (
  dev.has_menu_permission('arrears', 'create')
  or dev.has_menu_permission('arrears', 'update')
);

drop policy if exists "dev_users_select" on dev.users;
create policy "dev_users_select" on dev.users for select to authenticated
using (
  id = (select auth.uid())
  or dev.has_menu_permission('income', 'view')
  or dev.has_menu_permission('review', 'view')
  or dev.has_menu_permission('rbac', 'view')
);

drop policy if exists "dev_funds_select" on dev.finance_funds;
create policy "dev_funds_select" on dev.finance_funds for select to authenticated using (true);

drop policy if exists "dev_funds_all" on dev.finance_funds;
create policy "dev_funds_all" on dev.finance_funds for all to authenticated
using (
  dev.has_menu_permission('funds', 'create')
  or dev.has_menu_permission('funds', 'update')
  or dev.has_menu_permission('funds', 'delete')
)
with check (
  dev.has_menu_permission('funds', 'create')
  or dev.has_menu_permission('funds', 'update')
  or dev.has_menu_permission('funds', 'delete')
);

drop policy if exists "dev_bills_select" on dev.bills;
create policy "dev_bills_select" on dev.bills for select to authenticated
using (
  dev.has_menu_permission('review', 'view')
  or dev.has_menu_permission('funds', 'view')
  or dev.has_menu_permission('arrears', 'view')
  or (
    dev.has_menu_permission('bills', 'view')
    and house_id = dev.current_warga_house_id()
  )
);

drop policy if exists "dev_bills_manage" on dev.bills;
create policy "dev_bills_manage" on dev.bills for all to authenticated
using (dev.has_menu_permission('funds', 'update'))
with check (dev.has_menu_permission('funds', 'update'));

drop policy if exists "dev_payments_select" on dev.payments;
create policy "dev_payments_select" on dev.payments for select to authenticated using (true);

drop policy if exists "dev_payments_insert" on dev.payments;
create policy "dev_payments_insert" on dev.payments for insert to authenticated
with check (
  dev.has_menu_permission('bills', 'create')
  or dev.has_menu_permission('income', 'create')
);

drop policy if exists "dev_payments_update" on dev.payments;
create policy "dev_payments_update" on dev.payments for update to authenticated
using (dev.has_menu_permission('review', 'update'))
with check (dev.has_menu_permission('review', 'update'));

drop policy if exists "dev_expenses_select" on dev.expenses;
create policy "dev_expenses_select" on dev.expenses for select to authenticated using (true);

drop policy if exists "dev_expenses_all" on dev.expenses;
create policy "dev_expenses_all" on dev.expenses for all to authenticated
using (
  dev.has_menu_permission('expenses', 'create')
  or dev.has_menu_permission('expenses', 'update')
  or dev.has_menu_permission('expenses', 'delete')
)
with check (
  dev.has_menu_permission('expenses', 'create')
  or dev.has_menu_permission('expenses', 'update')
  or dev.has_menu_permission('expenses', 'delete')
);

drop policy if exists "dev_ronda_select" on dev.ronda_schedules;
create policy "dev_ronda_select" on dev.ronda_schedules for select to authenticated using (true);

drop policy if exists "dev_ronda_all" on dev.ronda_schedules;
create policy "dev_ronda_all" on dev.ronda_schedules for all to authenticated
using (
  dev.has_menu_permission('ronda', 'create')
  or dev.has_menu_permission('ronda', 'update')
  or dev.has_menu_permission('ronda', 'delete')
)
with check (
  dev.has_menu_permission('ronda', 'create')
  or dev.has_menu_permission('ronda', 'update')
  or dev.has_menu_permission('ronda', 'delete')
);

drop policy if exists "pengurus members visible to permitted users" on dev.pengurus_members;
create policy "pengurus members visible to permitted users" on dev.pengurus_members for select to authenticated
using (dev.has_menu_permission('pengurus', 'view'));

drop policy if exists "pengurus members insert permission" on dev.pengurus_members;
create policy "pengurus members insert permission" on dev.pengurus_members for insert to authenticated
with check (dev.has_menu_permission('pengurus', 'create'));

drop policy if exists "pengurus members update permission" on dev.pengurus_members;
create policy "pengurus members update permission" on dev.pengurus_members for update to authenticated
using (dev.has_menu_permission('pengurus', 'update'))
with check (dev.has_menu_permission('pengurus', 'update'));

drop policy if exists "pengurus members delete permission" on dev.pengurus_members;
create policy "pengurus members delete permission" on dev.pengurus_members for delete to authenticated
using (dev.has_menu_permission('pengurus', 'delete'));

-- 11. Salin Seluruh Data Awal / Seed dari Schema public ke Schema dev (jika dev masih kosong)
insert into dev.roles select * from public.roles on conflict do nothing;
insert into dev.menus select * from public.menus on conflict do nothing;
insert into dev.role_menus select * from public.role_menus on conflict do nothing;
insert into dev.houses select * from public.houses on conflict do nothing;
insert into dev.warga select * from public.warga on conflict do nothing;
insert into dev.warga_pii select * from public.warga_pii on conflict do nothing;
insert into dev.house_claim_codes select * from public.house_claim_codes on conflict do nothing;
insert into dev.users (id, username, full_name, role_id, warga_id, must_change_password, is_active, created_at, updated_at)
select id, username, full_name, role_id, warga_id, must_change_password, is_active, created_at, updated_at
from public.users
on conflict do nothing;
insert into dev.finance_funds select * from public.finance_funds on conflict do nothing;
insert into dev.bills select * from public.bills on conflict do nothing;
insert into dev.payments select * from public.payments on conflict do nothing;
insert into dev.expenses select * from public.expenses on conflict do nothing;
insert into dev.ronda_schedules select * from public.ronda_schedules on conflict do nothing;
insert into dev.pengurus_members select * from public.pengurus_members on conflict do nothing;

-- 12. Sinkronkan Nilai Sequence ID di dev
select setval(pg_get_serial_sequence('dev.roles', 'id'), coalesce(max(id), 1)) from dev.roles;
select setval(pg_get_serial_sequence('dev.menus', 'id'), coalesce(max(id), 1)) from dev.menus;
select setval(pg_get_serial_sequence('dev.houses', 'id'), coalesce(max(id), 1)) from dev.houses;
select setval(pg_get_serial_sequence('dev.warga', 'id'), coalesce(max(id), 1)) from dev.warga;
select setval(pg_get_serial_sequence('dev.finance_funds', 'id'), coalesce(max(id), 1)) from dev.finance_funds;
select setval(pg_get_serial_sequence('dev.bills', 'id'), coalesce(max(id), 1)) from dev.bills;
select setval(pg_get_serial_sequence('dev.payments', 'id'), coalesce(max(id), 1)) from dev.payments;
select setval(pg_get_serial_sequence('dev.expenses', 'id'), coalesce(max(id), 1)) from dev.expenses;
select setval(pg_get_serial_sequence('dev.ronda_schedules', 'id'), coalesce(max(id), 1)) from dev.ronda_schedules;
select setval(pg_get_serial_sequence('dev.pengurus_members', 'id'), coalesce(max(id), 1)) from dev.pengurus_members;

-- 13. Grant Permissions Final & Reload Schema Cache
grant all on all tables in schema dev to anon, authenticated, service_role;
grant all on all routines in schema dev to anon, authenticated, service_role;
grant all on all sequences in schema dev to anon, authenticated, service_role;
revoke insert, update, delete on dev.users from anon, authenticated;

alter table dev.resident_documents enable row level security;
revoke all on dev.resident_documents from public, anon, authenticated;
grant select on dev.resident_documents to authenticated;
grant all on dev.resident_documents to service_role;
revoke insert, update, delete on dev.resident_documents from anon, authenticated;

drop policy if exists dev_resident_documents_select on dev.resident_documents;
create policy dev_resident_documents_select
on dev.resident_documents for select to authenticated
using (
  (
    user_id = (select auth.uid())
    and exists (
      select 1 from dev.users u
      where u.id = (select auth.uid()) and u.is_active
    )
  )
  or (
    dev.current_user_role() in ('SEKRETARIS', 'ADMIN')
    and dev.has_menu_permission('arrears', 'view')
  )
);

drop policy if exists dev_resident_docs_objects_select on storage.objects;
drop policy if exists dev_resident_docs_objects_insert on storage.objects;
drop policy if exists dev_resident_docs_objects_update on storage.objects;
drop policy if exists dev_resident_docs_objects_delete on storage.objects;
create policy dev_resident_docs_objects_select
on storage.objects for select to authenticated
using (
  bucket_id = 'resident-documents'
  and name like 'dev/%'
  and (
    (
      (storage.foldername(name))[2] = (select auth.uid())::text
      and exists (
        select 1 from dev.users u
        where u.id = (select auth.uid()) and u.is_active
      )
    )
    or (
      dev.current_user_role() in ('SEKRETARIS', 'ADMIN')
      and dev.has_menu_permission('arrears', 'view')
      and exists (select 1 from dev.resident_documents d where d.object_path = storage.objects.name)
    )
  )
);
create policy dev_resident_docs_objects_insert
on storage.objects for insert to authenticated
with check (
  bucket_id = 'resident-documents'
  and (
    name = 'dev/' || (select auth.uid())::text || '/KTP.webp'
    or name = 'dev/' || (select auth.uid())::text || '/KK.webp'
  )
  and exists (
    select 1 from dev.users u
    where u.id = (select auth.uid())
      and u.is_active
      and u.resident_type in ('OWNER', 'TENANT')
  )
);
create policy dev_resident_docs_objects_update
on storage.objects for update to authenticated
using (
  bucket_id = 'resident-documents'
  and name like 'dev/%'
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and exists (
    select 1 from dev.users u
    where u.id = (select auth.uid()) and u.is_active
  )
)
with check (
  bucket_id = 'resident-documents'
  and name like 'dev/%'
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and exists (
    select 1 from dev.users u
    where u.id = (select auth.uid()) and u.is_active
  )
);
create policy dev_resident_docs_objects_delete
on storage.objects for delete to authenticated
using (
  bucket_id = 'resident-documents'
  and name like 'dev/%'
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and exists (
    select 1 from dev.users u
    where u.id = (select auth.uid()) and u.is_active
  )
);

notify pgrst, 'reload schema';
notify pgrst, 'reload config';

-- Selesai!
