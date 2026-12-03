-- ==============================================================================
-- SETUP RPC FUNCTIONS UNTUK SCHEMA DEV
-- ==============================================================================
-- Saat frontend berjalan di local dengan VITE_SUPABASE_SCHEMA=dev,
-- PostgREST mengeksekusi RPC functions di dalam schema 'dev'.
-- Skrip ini mendaftarkan seluruh RPC functions agar beroperasi pada tabel-tabel dev.*
-- ==============================================================================

-- 0. Pastikan Kolom Baru di Tabel houses & warga serta View v_house_arrears Sudah Tersedia (dev & public)
do $$
declare
  sch text;
begin
  for sch in select nspname from pg_namespace where nspname in ('dev', 'public')
  loop
    execute format('alter table %I.houses add column if not exists owner_phone text;', sch);
    execute format('alter table %I.houses drop constraint if exists houses_occupancy_status_check;', sch);
    execute format('alter table %I.houses add constraint houses_occupancy_status_check check (occupancy_status in (''OWNER_OCCUPIED'', ''RENTED'', ''VACANT''));', sch);
    execute format('alter table %I.warga add column if not exists ktp_verified boolean not null default false;', sch);
    execute format('alter table %I.warga add column if not exists kk_verified boolean not null default false;', sch);
    execute format('alter table %I.warga add column if not exists ktp_verified_at timestamptz default null;', sch);
    execute format('alter table %I.warga add column if not exists kk_verified_at timestamptz default null;', sch);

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

    execute format('drop view if exists %I.v_house_arrears cascade;', sch);
    execute format($view$
      create or replace view %I.v_house_arrears with (security_invoker = false) as
      select h.id as house_id,
             h.house_code,
             h.block_code,
             h.house_number,
             h.is_active,
             h.occupancy_status,
             %I.get_house_owner_phone_for_manager(h.id) as owner_phone,
             w.id as warga_id,
             w.head_name,
             coalesce(w.ktp_verified, false) as ktp_verified,
             coalesce(w.kk_verified, false) as kk_verified,
             app_private.get_warga_phone_masked_schema(%L, w.id) as phone_masked,
             app_private.get_warga_phone_for_manager_schema(%L, w.id) as phone,
             cc.claim_code,
             exists(
               select 1
               from %I.users u
               where u.warga_id = w.id and u.is_active
             ) as has_account,
             count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
             coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
      from %I.houses h
      join %I.warga w on w.house_id = h.id
      left join %I.house_claim_codes cc on cc.house_id = h.id
      left join %I.bills b on b.house_id = h.id
      where %I.has_menu_permission('arrears', 'view')
      group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
               h.occupancy_status, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code;

      grant select on %I.v_house_arrears to authenticated;
    $view$, sch, sch, sch, sch, sch, sch, sch, sch, sch, sch, sch);
  end loop;
end $$;

-- 1. Helper Identitas & Role di dev
create or replace function dev.current_user_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select r.role_key
  from dev.users u
  join dev.roles r on r.id = u.role_id
  where u.id = (select auth.uid()) and u.is_active;
$$;

create or replace function dev.current_warga_house_id()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(u.house_id, w.house_id)
  from dev.users u
  left join dev.warga w on w.id = u.warga_id
  where u.id = (select auth.uid())
    and u.is_active
    and u.resident_type in ('OWNER', 'TENANT');
$$;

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
  )
  or (
    -- Admin selalu memiliki akses RBAC dan Role Menu
    target_menu in ('rbac', 'role_menu')
    and exists (
      select 1
      from dev.users u
      join dev.roles r on r.id = u.role_id
      where u.id = (select auth.uid())
        and u.is_active
        and r.role_key = 'ADMIN'
    )
  );
$$;

grant execute on function dev.has_menu_permission(text, text) to authenticated;

create or replace function dev.generate_random_claim_code()
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  output_code text := '';
  idx integer;
begin
  for idx in 1..6 loop
    output_code := output_code || substr(alphabet, floor(random() * length(alphabet) + 1)::integer, 1);
  end loop;
  return output_code;
end;
$$;

create or replace function dev.house_has_user_account(target_house_id bigint)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from dev.users u
    join dev.warga w on w.id = u.warga_id
    where w.house_id = target_house_id
      and u.is_active
  );
$$;

grant execute on function dev.current_user_role() to authenticated;
grant execute on function dev.current_warga_house_id() to authenticated;
grant execute on function dev.generate_random_claim_code() to authenticated;
grant execute on function dev.house_has_user_account(bigint) to authenticated;

-- 2. Ringkasan Keuangan Publik (dev.get_public_finance_summary)
create or replace function dev.get_public_finance_summary()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with fund_totals as (
    select
      f.id,
      f.name,
      f.type,
      f.status,
      coalesce(sum(p.amount_paid) filter (where p.status = 'APPROVED'), 0) as total_income,
      coalesce((
        select sum(e.amount)
        from dev.expenses e
        where e.fund_id = f.id and e.status = 'APPROVED'
      ), 0) as total_expense
    from dev.finance_funds f
    left join dev.payments p on p.fund_id = f.id
    group by f.id, f.name, f.type, f.status
  )
  select jsonb_build_object(
    'funds', coalesce(jsonb_agg(jsonb_build_object(
      'fund_id', id,
      'fund_name', name,
      'fund_type', type,
      'fund_status', status,
      'total_income', total_income::text,
      'total_expense', total_expense::text,
      'current_balance', (total_income - total_expense)::text
    ) order by id), '[]'::jsonb),
    'totalIncome', coalesce(sum(total_income), 0)::text,
    'totalExpense', coalesce(sum(total_expense), 0)::text,
    'currentBalance', coalesce(sum(total_income - total_expense), 0)::text
  )
  from fund_totals;
$$;

grant execute on function dev.get_public_finance_summary() to anon, authenticated;

-- 3. Profil Warga (dev.get_warga_profile & dev.update_warga_profile)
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
    'residentType', u.resident_type,
    'houseCode', h.house_code,
    'blockCode', h.block_code,
    'houseNumber', h.house_number,
    'headName', case when u.resident_type = 'TENANT' then u.full_name else w.head_name end,
    'occupancyStatus', case when u.resident_type = 'TENANT' then 'RENTED' else h.occupancy_status end,
    'ownerPhone', case when u.resident_type = 'TENANT' then null else h.owner_phone end,
    'ktpVerified', case when u.resident_type = 'TENANT' then false else coalesce(w.ktp_verified, false) end,
    'kkVerified', case when u.resident_type = 'TENANT' then false else coalesce(w.kk_verified, false) end,
    'phone', case when u.resident_type = 'TENANT' then null else app_private.decrypt_phone(w.id) end,
    'phoneMasked', case when u.resident_type = 'TENANT' then null else pii.phone_masked end,
    'createdAt', u.created_at
  )
  into result_payload
  from dev.users u
  left join dev.warga w on w.id = u.warga_id
  join dev.houses h on h.id = coalesce(u.house_id, w.house_id)
  left join dev.warga_pii pii on pii.warga_id = w.id
  where u.id = auth.uid()
    and u.is_active
    and u.resident_type in ('OWNER', 'TENANT');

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
  current_resident_type text;
  target_warga_id bigint;
  target_house_id bigint;
begin
  if not dev.has_menu_permission('profile', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah profil.';
  end if;

  if normalized_full_name = '' or length(normalized_full_name) > 120 then
    raise exception 'Nama lengkap akun wajib diisi (maksimal 120 karakter).';
  end if;

  select u.resident_type, u.warga_id, coalesce(u.house_id, w.house_id)
  into current_resident_type, target_warga_id, target_house_id
  from dev.users u
  left join dev.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if current_resident_type is null or target_house_id is null then
    raise exception 'Data warga Anda tidak ditemukan.';
  end if;

  if current_resident_type = 'TENANT' then
    update dev.users
    set full_name = normalized_full_name,
        updated_at = now()
    where id = auth.uid();
    return;
  end if;

  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status kepemilikan tidak valid.';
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

grant execute on function dev.get_warga_profile() to authenticated;
grant execute on function dev.update_warga_profile(text, text, text, text, text) to authenticated;

-- 4. Pengajuan & Review Pembayaran (dev.submit_resident_payment & dev.review_payment)
create or replace function dev.submit_resident_payment(
  requested_bill_id bigint,
  requested_amount bigint,
  requested_proof_url text default null,
  requested_notes text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill_row dev.bills%rowtype;
  resident_house_id bigint;
begin
  if not dev.has_menu_permission('bills', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  resident_house_id := dev.current_warga_house_id();

  select * into bill_row
  from dev.bills
  where id = requested_bill_id and house_id = resident_house_id
  for update;

  if not found then
    raise exception 'Tagihan tidak ditemukan.';
  end if;
  if bill_row.status <> 'UNPAID' then
    raise exception 'Tagihan sudah dibayar atau sedang menunggu verifikasi.';
  end if;
  if bill_row.amount_due <> requested_amount then
    raise exception 'Nominal pembayaran harus sesuai dengan tagihan.';
  end if;

  insert into dev.payments (
    bill_id, house_id, fund_id, amount_paid, payment_method, proof_url,
    notes, status, submitted_by
  ) values (
    bill_row.id, resident_house_id, bill_row.fund_id, requested_amount, 'TRANSFER',
    nullif(requested_proof_url, ''), nullif(requested_notes, ''), 'PENDING', auth.uid()
  );

  update dev.bills set status = 'PENDING' where id = bill_row.id;
end;
$$;

create or replace function dev.review_payment(
  requested_payment_id bigint,
  requested_action text,
  requested_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment_row dev.payments%rowtype;
begin
  if not dev.has_menu_permission('review', 'update') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  if requested_action not in ('approve', 'reject') then
    raise exception 'Aksi verifikasi tidak valid.';
  end if;
  if requested_action = 'reject' and length(trim(coalesce(requested_reason, ''))) = 0 then
    raise exception 'Alasan penolakan wajib diisi.';
  end if;

  select * into payment_row
  from dev.payments
  where id = requested_payment_id
  for update;

  if not found then
    raise exception 'Pembayaran tidak ditemukan.';
  end if;
  if payment_row.status <> 'PENDING' then
    raise exception 'Pembayaran sudah diverifikasi.';
  end if;

  if payment_row.bill_id is not null then
    update dev.bills
    set status = case when requested_action = 'approve' then 'PAID' else 'UNPAID' end,
        paid_at = case when requested_action = 'approve' then now() else null end
    where id = payment_row.bill_id and status = 'PENDING';

    if not found then
      raise exception 'Status tagihan tidak sesuai untuk diverifikasi.';
    end if;
  end if;

  update dev.payments
  set status = case when requested_action = 'approve' then 'APPROVED' else 'REJECTED' end,
      reject_reason = case when requested_action = 'reject' then trim(requested_reason) else null end,
      verified_by = auth.uid(),
      verified_at = now()
  where id = payment_row.id;
end;
$$;

grant execute on function dev.submit_resident_payment(bigint, bigint, text, text) to authenticated;
grant execute on function dev.review_payment(bigint, text, text) to authenticated;

-- 5. Manajemen Pos Keuangan (dev.create_fund, dev.update_fund, dev.delete_fund)
create or replace function dev.create_fund(
  requested_name text,
  requested_type text,
  requested_amount_per_house bigint,
  requested_description text default null,
  requested_start_date date default null,
  requested_end_date date default null,
  requested_due_day smallint default 10,
  requested_status text default 'ACTIVE'
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_id bigint;
  normalized_status text := coalesce(requested_status, 'ACTIVE');
  normalized_due_day smallint := case when requested_type = 'RECURRING' then coalesce(requested_due_day, 10) else null end;
  current_period text := to_char(now(), 'YYYY-MM');
  event_period text;
  computed_due_date date;
begin
  if not dev.has_menu_permission('funds', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  if requested_type not in ('RECURRING', 'EVENT') or requested_amount_per_house < 0 then
    raise exception 'Jenis atau nominal pos keuangan tidak valid.';
  end if;

  if normalized_status not in ('ACTIVE', 'CLOSED') then
    raise exception 'Status pos keuangan tidak valid.';
  end if;

  if requested_start_date is not null and requested_end_date is not null and requested_end_date < requested_start_date then
    raise exception 'Bulan selesai tidak boleh lebih awal dari bulan mulai.';
  end if;

  if requested_type = 'RECURRING' and (normalized_due_day < 1 or normalized_due_day > 28) then
    raise exception 'Tanggal jatuh tempo harus antara 1 sampai 28.';
  end if;

  insert into dev.finance_funds (
    name, type, amount_per_house, description, start_date, end_date, due_day, status, created_by
  ) values (
    trim(requested_name),
    requested_type,
    requested_amount_per_house,
    nullif(trim(requested_description), ''),
    requested_start_date,
    requested_end_date,
    normalized_due_day,
    normalized_status,
    auth.uid()
  ) returning id into new_id;

  if normalized_status = 'ACTIVE'
     and requested_amount_per_house > 0
     and (requested_start_date is null or to_char(requested_start_date, 'YYYY-MM') <= current_period)
     and (requested_end_date is null or to_char(requested_end_date, 'YYYY-MM') >= current_period)
  then
    if requested_type = 'RECURRING' then
      computed_due_date := to_date(
        current_period || '-' || lpad(normalized_due_day::text, 2, '0'),
        'YYYY-MM-DD'
      );
      insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
      select new_id, h.id, current_period, requested_amount_per_house, computed_due_date
      from dev.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do nothing;
    else
      event_period := coalesce(to_char(requested_start_date, 'YYYY-MM'), current_period);
      computed_due_date := coalesce(requested_end_date, requested_start_date);
      insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
      select new_id, h.id, event_period, requested_amount_per_house, computed_due_date
      from dev.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do nothing;
    end if;
  end if;

  return new_id;
end;
$$;

create or replace function dev.update_fund(
  requested_fund_id bigint,
  requested_name text,
  requested_type text,
  requested_amount_per_house bigint,
  requested_description text default null,
  requested_start_date date default null,
  requested_end_date date default null,
  requested_due_day smallint default 10,
  requested_status text default 'ACTIVE'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_due_day smallint := case when requested_type = 'RECURRING' then coalesce(requested_due_day, 10) else null end;
  current_period text := to_char(now(), 'YYYY-MM');
  event_period text;
  computed_due_date date;
begin
  if not dev.has_menu_permission('funds', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah pos keuangan.';
  end if;

  if requested_type not in ('RECURRING', 'EVENT') or requested_amount_per_house < 0 then
    raise exception 'Jenis atau nominal pos keuangan tidak valid.';
  end if;

  if requested_status not in ('ACTIVE', 'CLOSED') then
    raise exception 'Status pos keuangan tidak valid.';
  end if;

  if requested_start_date is not null and requested_end_date is not null and requested_end_date < requested_start_date then
    raise exception 'Bulan selesai tidak boleh lebih awal dari bulan mulai.';
  end if;

  if requested_type = 'RECURRING' and (normalized_due_day < 1 or normalized_due_day > 28) then
    raise exception 'Tanggal jatuh tempo harus antara 1 sampai 28.';
  end if;

  update dev.finance_funds
  set name = trim(requested_name),
      type = requested_type,
      amount_per_house = requested_amount_per_house,
      description = nullif(trim(requested_description), ''),
      start_date = requested_start_date,
      end_date = requested_end_date,
      due_day = normalized_due_day,
      status = requested_status
  where id = requested_fund_id;

  if requested_status = 'ACTIVE' and requested_amount_per_house > 0 then
    if requested_type = 'RECURRING' then
      if (requested_start_date is null or to_char(requested_start_date, 'YYYY-MM') <= current_period)
         and (requested_end_date is null or to_char(requested_end_date, 'YYYY-MM') >= current_period)
      then
        computed_due_date := to_date(
          current_period || '-' || lpad(normalized_due_day::text, 2, '0'),
          'YYYY-MM-DD'
        );
        insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
        select requested_fund_id, h.id, current_period, requested_amount_per_house, computed_due_date
        from dev.houses h
        where h.is_active
        on conflict (fund_id, house_id, period_key) do update
        set amount_due = excluded.amount_due,
            due_date = excluded.due_date
        where dev.bills.status = 'UNPAID';
      end if;
    else
      event_period := coalesce(to_char(requested_start_date, 'YYYY-MM'), current_period);
      computed_due_date := coalesce(requested_end_date, requested_start_date);
      insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
      select requested_fund_id, h.id, event_period, requested_amount_per_house, computed_due_date
      from dev.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do update
      set amount_due = excluded.amount_due,
          due_date = excluded.due_date
      where dev.bills.status = 'UNPAID';
    end if;
  elsif requested_status = 'CLOSED' then
    delete from dev.bills
    where fund_id = requested_fund_id
      and status = 'UNPAID';
  end if;
end;
$$;

create or replace function dev.delete_fund(requested_fund_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  has_payments boolean;
  has_expenses boolean;
begin
  if not dev.has_menu_permission('funds', 'delete') then
    raise exception 'Anda tidak memiliki akses untuk menghapus pos keuangan.';
  end if;

  select exists (
    select 1 from dev.payments where fund_id = requested_fund_id
  ) into has_payments;

  if has_payments then
    raise exception 'Pos keuangan tidak dapat dihapus karena sudah ada riwayat pembayaran warga. Silakan ubah status pos menjadi CLOSED (Ditutup).';
  end if;

  select exists (
    select 1 from dev.expenses where fund_id = requested_fund_id
  ) into has_expenses;

  if has_expenses then
    raise exception 'Pos keuangan tidak dapat dihapus karena sudah ada riwayat pengeluaran kas. Silakan ubah status pos menjadi CLOSED (Ditutup).';
  end if;

  delete from dev.bills where fund_id = requested_fund_id;
  delete from dev.finance_funds where id = requested_fund_id;
end;
$$;

grant execute on function dev.create_fund(text, text, bigint, text, date, date, smallint, text) to authenticated;
grant execute on function dev.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) to authenticated;
grant execute on function dev.delete_fund(bigint) to authenticated;

-- 6. Tagihan & Kas (dev.generate_bills, dev.sync_resident_bills, dev.get_unpaid_bills_for_cash, dev.record_cash_payment)
create or replace function dev.generate_bills(requested_fund_id bigint, requested_period_key text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  fund_row dev.finance_funds%rowtype;
  created_count integer;
  computed_due_date date;
begin
  if not dev.has_menu_permission('funds', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  select * into fund_row from dev.finance_funds where id = requested_fund_id;
  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;
  if fund_row.status <> 'ACTIVE' then
    raise exception 'Pos keuangan sudah ditutup.';
  end if;

  computed_due_date := to_date(
    trim(requested_period_key) || '-' || lpad(coalesce(fund_row.due_day, 10)::text, 2, '0'),
    'YYYY-MM-DD'
  );

  insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
  select fund_row.id, h.id, trim(requested_period_key), fund_row.amount_per_house, computed_due_date
  from dev.houses h
  where h.is_active
  on conflict (fund_id, house_id, period_key) do nothing;

  get diagnostics created_count = row_count;
  return created_count;
end;
$$;

create or replace function dev.sync_resident_bills()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  resident_house_id bigint;
  current_period text := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM');
begin
  if not dev.has_menu_permission('bills', 'view') then
    return;
  end if;

  resident_house_id := dev.current_warga_house_id();

  if resident_house_id is not null then
    insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
    select f.id,
           resident_house_id,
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

    insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
    select f.id,
           resident_house_id,
           coalesce(to_char(f.start_date, 'YYYY-MM'), current_period),
           f.amount_per_house,
           coalesce(f.end_date, f.start_date)
    from dev.finance_funds f
    where f.status = 'ACTIVE'
      and f.type = 'EVENT'
      and f.amount_per_house > 0
      and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
      and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
      and not exists (
        select 1 from dev.bills b
        where b.fund_id = f.id and b.house_id = resident_house_id
      )
    on conflict (fund_id, house_id, period_key) do nothing;
  end if;
end;
$$;

create or replace function dev.get_unpaid_bills_for_cash()
returns table (
  bill_id bigint,
  house_id bigint,
  house_code text,
  head_name text,
  fund_id bigint,
  fund_name text,
  fund_type text,
  period_key text,
  amount_due text,
  due_date text
)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  current_period text := to_char(now(), 'YYYY-MM');
begin
  if not dev.has_menu_permission('income', 'view') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         h.id,
         current_period,
         f.amount_per_house,
         to_date(current_period || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'), 'YYYY-MM-DD')
  from dev.finance_funds f
  cross join dev.houses h
  where f.status = 'ACTIVE'
    and f.type = 'RECURRING'
    and f.amount_per_house > 0
    and h.is_active
    and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
    and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
  on conflict (fund_id, house_id, period_key) do nothing;

  insert into dev.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         h.id,
         coalesce(to_char(f.start_date, 'YYYY-MM'), current_period),
         f.amount_per_house,
         coalesce(f.end_date, f.start_date)
  from dev.finance_funds f
  cross join dev.houses h
  where f.status = 'ACTIVE'
    and f.type = 'EVENT'
    and f.amount_per_house > 0
    and h.is_active
    and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
    and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    and not exists (
      select 1 from dev.bills b
      where b.fund_id = f.id and b.house_id = h.id
    )
  on conflict (fund_id, house_id, period_key) do nothing;

  return query
  select b.id as bill_id,
         h.id as house_id,
         h.house_code,
         w.head_name,
         f.id as fund_id,
         f.name as fund_name,
         f.type as fund_type,
         b.period_key,
         b.amount_due::text,
         b.due_date::text
  from dev.bills b
  join dev.houses h on h.id = b.house_id
  join dev.finance_funds f on f.id = b.fund_id
  left join dev.warga w on w.house_id = h.id
  where b.status = 'UNPAID'
    and f.status = 'ACTIVE'
    and h.is_active
  order by h.house_code asc, b.due_date asc nulls last;
end;
$$;

create or replace function dev.record_cash_payment(requested_bill_id bigint, requested_amount bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill_row dev.bills%rowtype;
begin
  if not dev.has_menu_permission('income', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  select * into bill_row from dev.bills where id = requested_bill_id for update;
  if not found then
    raise exception 'Tagihan tidak ditemukan.';
  end if;
  if bill_row.status <> 'UNPAID' then
    raise exception 'Tagihan sudah dibayar atau sedang menunggu verifikasi.';
  end if;
  if bill_row.amount_due <> requested_amount then
    raise exception 'Nominal pembayaran harus sesuai dengan tagihan.';
  end if;

  insert into dev.payments (
    bill_id, house_id, fund_id, amount_paid, payment_method, status,
    submitted_by, verified_by, verified_at
  ) values (
    bill_row.id, bill_row.house_id, bill_row.fund_id, requested_amount, 'CASH',
    'APPROVED', auth.uid(), auth.uid(), now()
  );
  update dev.bills set status = 'PAID', paid_at = now() where id = bill_row.id;
end;
$$;

grant execute on function dev.generate_bills(bigint, text) to authenticated;
grant execute on function dev.sync_resident_bills() to authenticated;
grant execute on function dev.get_unpaid_bills_for_cash() to authenticated;
grant execute on function dev.record_cash_payment(bigint, bigint) to authenticated;

-- 7. Pemasukan Lain & Pengeluaran (dev.record_other_income & dev.create_expense)
create or replace function dev.record_other_income(
  requested_fund_id bigint,
  requested_source text,
  requested_amount bigint,
  requested_method text,
  requested_notes text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_id bigint;
begin
  if not dev.has_menu_permission('income', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  if requested_amount <= 0 or requested_method not in ('TRANSFER', 'CASH') then
    raise exception 'Nominal atau metode pemasukan tidak valid.';
  end if;
  if not exists (
    select 1 from dev.finance_funds
    where id = requested_fund_id and status = 'ACTIVE'
  ) then
    raise exception 'Pos keuangan tidak ditemukan atau sudah ditutup.';
  end if;

  insert into dev.payments (
    fund_id, income_source, amount_paid, payment_method, notes, status,
    submitted_by, verified_by, verified_at
  ) values (
    requested_fund_id, trim(requested_source), requested_amount, requested_method,
    nullif(trim(requested_notes), ''), 'APPROVED', auth.uid(), auth.uid(), now()
  ) returning id into new_id;
  return new_id;
end;
$$;

create or replace function dev.create_expense(
  requested_fund_id bigint,
  requested_title text,
  requested_amount bigint,
  requested_date date,
  requested_description text default null,
  requested_proof_url text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_id bigint;
begin
  if not dev.has_menu_permission('expenses', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  if requested_amount <= 0 or length(trim(coalesce(requested_title, ''))) = 0 then
    raise exception 'Judul atau nominal pengeluaran tidak valid.';
  end if;
  if not exists (
    select 1 from dev.finance_funds
    where id = requested_fund_id and status = 'ACTIVE'
  ) then
    raise exception 'Pos keuangan tidak ditemukan atau sudah ditutup.';
  end if;

  insert into dev.expenses (
    fund_id, title, amount, expense_date, description, proof_url, status, created_by
  ) values (
    requested_fund_id, trim(requested_title), requested_amount, requested_date,
    nullif(trim(requested_description), ''), nullif(trim(requested_proof_url), ''),
    'APPROVED', auth.uid()
  ) returning id into new_id;
  return new_id;
end;
$$;

grant execute on function dev.record_other_income(bigint, text, bigint, text, text) to authenticated;
grant execute on function dev.create_expense(bigint, text, bigint, date, text, text) to authenticated;

-- 8. Manajemen Rumah & Onboarding (dev.save_house_record, dev.set_house_active, dev.get_claimable_houses, dev.regenerate_house_claim_code)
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
    raise exception 'Status hunian tidak valid. Gunakan OWNER_OCCUPIED, RENTED, atau VACANT.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    insert into dev.houses (block_code, house_number, house_code, occupancy_status, owner_phone)
    values (normalized_block_code, normalized_house_number, normalized_house_code, normalized_occupancy,
            case when normalized_occupancy = 'RENTED' then nullif(normalized_owner_phone, '') else null end)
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

create or replace function dev.set_house_active(requested_house_id bigint, requested_active boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not dev.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  update dev.houses set is_active = requested_active where id = requested_house_id;
end;
$$;

create or replace function dev.regenerate_house_claim_code(requested_house_id bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_code text;
begin
  if not dev.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk membuat kode klaim.';
  end if;

  if not exists (select 1 from dev.houses where id = requested_house_id) then
    raise exception 'Data rumah tidak ditemukan.';
  end if;

  new_code := dev.generate_random_claim_code();

  insert into dev.house_claim_codes (house_id, claim_code, failed_attempts, locked_until, updated_at)
  values (requested_house_id, new_code, 0, null, now())
  on conflict (house_id) do update
  set claim_code = excluded.claim_code,
      failed_attempts = 0,
      locked_until = null,
      updated_at = now();

  return new_code;
end;
$$;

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

grant execute on function dev.save_house_record(bigint, text, text, text, text, text) to authenticated;
grant execute on function dev.set_house_active(bigint, boolean) to authenticated;

-- Gunakan periode WIB pada semua RPC dev yang membuat atau memfilter tagihan.
alter function dev.create_fund(text, text, bigint, text, date, date, smallint, text)
  set timezone to 'Asia/Jakarta';
alter function dev.update_fund(bigint, text, text, bigint, text, date, date, smallint, text)
  set timezone to 'Asia/Jakarta';
alter function dev.sync_resident_bills()
  set timezone to 'Asia/Jakarta';
alter function dev.save_house_record(bigint, text, text, text, text, text)
  set timezone to 'Asia/Jakarta';
alter function dev.get_unpaid_bills_for_cash()
  set timezone to 'Asia/Jakarta';
grant execute on function dev.regenerate_house_claim_code(bigint) to authenticated;
grant execute on function dev.get_claimable_houses() to anon, authenticated;

-- 9. Views Tambahan & Perbaikan Constraint FK di Schema dev
do $$
begin
  if not exists (select 1 from information_schema.table_constraints where constraint_schema = 'dev' and constraint_name = 'payments_submitted_by_fkey') then
    alter table dev.payments drop constraint if exists dev_payments_submitted_by_fkey;
    alter table dev.payments add constraint payments_submitted_by_fkey foreign key (submitted_by) references dev.users(id) on delete restrict;
  end if;
end $$;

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

grant select on dev.v_fund_summary to anon, authenticated;
grant select on dev.v_public_expenses to anon, authenticated;

-- 10. Auth & Admin RBAC RPCs di Schema dev
create or replace function dev.mark_password_changed()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update dev.users
  set must_change_password = false, updated_at = now()
  where id = (select auth.uid()) and is_active;

  if not found then
    raise exception 'Akun tidak aktif atau tidak ditemukan.';
  end if;
end;
$$;

create or replace function dev.save_role_menu_matrix(
  requested_role_id bigint,
  requested_permissions jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_role_key text;
  rbac_menu_id bigint;
  role_menu_id bigint;
begin
  if not (dev.has_menu_permission('role_menu', 'update') or dev.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk mengubah permission Role Menu.';
  end if;
  if jsonb_typeof(requested_permissions) <> 'array' then
    raise exception 'Format permission RBAC tidak valid.';
  end if;

  select role_key into target_role_key
  from dev.roles
  where id = requested_role_id;
  if target_role_key is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  select id into rbac_menu_id from dev.menus where menu_key = 'rbac';
  select id into role_menu_id from dev.menus where menu_key = 'role_menu';

  if exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    where p.menu_id is null
      or p.can_view is null
      or p.can_create is null
      or p.can_update is null
      or p.can_delete is null
      or (not p.can_view and (p.can_create or p.can_update or p.can_delete))
  ) then
    raise exception 'Kombinasi permission RBAC tidak valid: menu tidak boleh memiliki izin create/update/delete tanpa izin view.';
  end if;

  if target_role_key = 'ADMIN' and (
    not exists (
      select 1
      from jsonb_to_recordset(requested_permissions) as p(
        menu_id bigint,
        can_view boolean,
        can_create boolean,
        can_update boolean,
        can_delete boolean
      )
      where p.menu_id = rbac_menu_id and p.can_view and p.can_update
    )
    or not exists (
      select 1
      from jsonb_to_recordset(requested_permissions) as p(
        menu_id bigint,
        can_view boolean,
        can_create boolean,
        can_update boolean,
        can_delete boolean
      )
      where p.menu_id = role_menu_id and p.can_view and p.can_update
    )
  ) then
    raise exception 'Role ADMIN harus tetap memiliki akses melihat dan mengubah Manajemen RBAC dan Role Menu.';
  end if;

  if target_role_key = 'ADMIN' and exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    join dev.menus m on m.id = p.menu_id
    where m.menu_key not in ('rbac', 'role_menu')
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Role ADMIN hanya dapat memiliki akses ke menu Manajemen RBAC dan Role Menu.';
  end if;

  if target_role_key <> 'ADMIN' and exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    join dev.menus m on m.id = p.menu_id
    where m.menu_key in ('rbac', 'role_menu')
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Menu Manajemen RBAC dan Role Menu hanya dapat diberikan ke role ADMIN.';
  end if;

  if target_role_key <> 'WARGA' and exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    join dev.menus m on m.id = p.menu_id
    where m.menu_key = 'bills'
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Menu tagihan warga hanya dapat diberikan ke role WARGA.';
  end if;

  insert into dev.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
  select requested_role_id, p.menu_id, p.can_view, p.can_create, p.can_update, p.can_delete
  from jsonb_to_recordset(requested_permissions) as p(
    menu_id bigint,
    can_view boolean,
    can_create boolean,
    can_update boolean,
    can_delete boolean
  )
  on conflict (role_id, menu_id) do update set
    can_view = excluded.can_view,
    can_create = excluded.can_create,
    can_update = excluded.can_update,
    can_delete = excluded.can_delete;
end;
$$;

create or replace function dev.create_rbac_role(
  requested_role_key text,
  requested_name text,
  requested_menu_ids bigint[]
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_role_key text := upper(trim(requested_role_key));
  normalized_name text := trim(requested_name);
  created_role_id bigint;
begin
  if not (dev.has_menu_permission('role_menu', 'update') or dev.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk membuat role.';
  end if;
  if normalized_role_key is null or normalized_role_key !~ '^[A-Z][A-Z0-9_]{1,29}$' then
    raise exception 'Kode role harus 2 sampai 30 karakter dan hanya berisi huruf kapital, angka, atau garis bawah.';
  end if;
  if normalized_name is null or normalized_name = '' or length(normalized_name) > 80 then
    raise exception 'Nama role wajib diisi dan maksimal 80 karakter.';
  end if;
  if exists (select 1 from dev.roles where role_key = normalized_role_key) then
    raise exception 'Kode role sudah digunakan.';
  end if;
  if requested_menu_ids is null or cardinality(requested_menu_ids) = 0 then
    raise exception 'Pilih setidaknya satu menu untuk role.';
  end if;

  insert into dev.roles (role_key, name)
  values (normalized_role_key, normalized_name)
  returning id into created_role_id;

  insert into dev.role_menus (role_id, menu_id, can_view)
  select created_role_id, m.id, m.id = any(requested_menu_ids)
  from dev.menus m;

  return created_role_id;
end;
$$;

create or replace function dev.set_user_active(
  requested_user_id uuid,
  requested_is_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_role_key text;
  current_is_active boolean;
  active_admin_count integer;
begin
  if requested_is_active is null then
    raise exception 'Status akun tidak valid.';
  end if;
  if not (dev.has_menu_permission('rbac', 'update') or dev.current_user_role() = 'ADMIN') then
    raise exception 'Anda tidak memiliki akses untuk mengubah status pengguna.';
  end if;
  if requested_user_id = (select auth.uid()) and not requested_is_active then
    raise exception 'Anda tidak dapat menonaktifkan akun sendiri.';
  end if;

  select r.role_key, u.is_active
  into target_role_key, current_is_active
  from dev.users u
  join dev.roles r on r.id = u.role_id
  where u.id = requested_user_id
  for update of u;
  if target_role_key is null then
    raise exception 'Profil pengguna tidak ditemukan.';
  end if;

  if target_role_key = 'ADMIN' and current_is_active and not requested_is_active then
    perform 1 from dev.roles where role_key = 'ADMIN' for update;
    select count(*) into active_admin_count
    from dev.users u
    join dev.roles r on r.id = u.role_id
    where u.is_active and r.role_key = 'ADMIN';
    if active_admin_count <= 1 then
      raise exception 'Tidak dapat menonaktifkan ADMIN terakhir yang aktif.';
    end if;
  end if;

  update dev.users
  set is_active = requested_is_active,
      updated_at = now()
  where id = requested_user_id;
end;
$$;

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

  select id into target_warga
  from dev.warga
  where house_id = target_house.id;

  if target_warga.id is null then
    raise exception 'Data warga untuk rumah ini belum tersedia.';
  end if;

  select id into target_role
  from dev.roles
  where role_key = 'WARGA';

  if target_role.id is null then
    raise exception 'Role WARGA tidak ditemukan di sistem.';
  end if;

  login_username := target_house.house_code;
  auth_email := lower(login_username) || '@auth.kaskita.invalid';
  pwd_hash := extensions.crypt(requested_password, extensions.gen_salt('bf'));

  select id, username into existing_user
  from dev.users
  where warga_id = target_warga.id;

  if existing_user.id is not null then
    login_username := existing_user.username;
    auth_email := lower(login_username) || '@auth.kaskita.invalid';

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

  update dev.warga
  set head_name = clean_full_name
  where id = target_warga.id;

  perform app_private.upsert_encrypted_phone(target_warga.id, clean_phone);

  update dev.houses
  set occupancy_status = clean_status,
      owner_phone = case when clean_status = 'RENTED' then clean_owner_phone else null end
  where id = target_house.id;

  delete from dev.house_claim_codes
  where house_id = target_house.id;

  return jsonb_build_object(
    'username', login_username,
    'houseCode', target_house.house_code,
    'message', 'Akun warga berhasil diaktifkan.'
  );
end;
$$;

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

grant execute on function dev.mark_password_changed() to authenticated;
grant execute on function dev.save_role_menu_matrix(bigint, jsonb) to authenticated;
grant execute on function dev.create_rbac_role(text, text, bigint[]) to authenticated;
grant execute on function dev.set_user_active(uuid, boolean) to authenticated;
grant execute on function dev.admin_save_warga_pii_phone(bigint, text) to anon, authenticated, service_role;
grant execute on function dev.claim_warga_account to anon, authenticated, service_role;
grant execute on function dev.admin_create_user to authenticated, service_role;
grant execute on function dev.admin_update_user to authenticated, service_role;
revoke all on function dev.admin_reset_warga_password(uuid, text) from public, anon, authenticated, service_role;

do $$
begin
  if to_regclass('dev.resident_documents') is null then
    return;
  end if;

  execute replace(
    replace(
      pg_get_functiondef('public.save_resident_document(text,text)'::regprocedure),
      'public.',
      'dev.'
    ),
    '''public''',
    '''dev'''
  );
  execute replace(
    pg_get_functiondef('public.review_resident_document(bigint,text,text)'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.track_resident_document_retention()'::regprocedure),
    'public.',
    'dev.'
  );

  execute 'revoke all on function dev.save_resident_document(text, text) from public, anon';
  execute 'grant execute on function dev.save_resident_document(text, text) to authenticated';
  execute 'revoke all on function dev.review_resident_document(bigint, text, text) from public, anon';
  execute 'grant execute on function dev.review_resident_document(bigint, text, text) to authenticated';
  execute 'revoke all on function dev.track_resident_document_retention() from public, anon, authenticated';

  execute 'drop trigger if exists users_resident_document_retention on dev.users';
  execute 'create trigger users_resident_document_retention before update of is_active or delete on dev.users for each row execute function dev.track_resident_document_retention()';
end $$;

-- Refresh PostgREST schema & config cache
notify pgrst, 'reload schema';
notify pgrst, 'reload config';
