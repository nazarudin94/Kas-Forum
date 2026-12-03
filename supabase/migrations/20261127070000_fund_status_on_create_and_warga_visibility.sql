-- Migration: Dukungan status (ACTIVE / CLOSED) saat buat pos baru,
-- serta memastikan pos nonaktif tidak memunculkan tagihan di warga
-- Dibuat: 2026-11-27

-- ─── 1. Perbarui create_fund agar menerima requested_status ──────────────────
drop function if exists public.create_fund(text, text, bigint, text, date, date, smallint);

create or replace function public.create_fund(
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
  if not public.has_menu_permission('funds', 'create') then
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

  insert into public.finance_funds (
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

  -- Jika status ACTIVE dan masuk periode berjalan, langsung buatkan tagihan untuk rumah aktif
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
      insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
      select new_id, h.id, current_period, requested_amount_per_house, computed_due_date
      from public.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do nothing;
    else
      event_period := coalesce(to_char(requested_start_date, 'YYYY-MM'), current_period);
      computed_due_date := coalesce(requested_end_date, requested_start_date);
      insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
      select new_id, h.id, event_period, requested_amount_per_house, computed_due_date
      from public.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do nothing;
    end if;
  end if;

  return new_id;
end;
$$;

-- ─── 2. Perbarui update_fund agar sinkron saat diaktifkan / dinonaktifkan ────
create or replace function public.update_fund(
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
  if not public.has_menu_permission('funds', 'update') then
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

  update public.finance_funds
  set name = trim(requested_name),
      type = requested_type,
      amount_per_house = requested_amount_per_house,
      description = nullif(trim(requested_description), ''),
      start_date = requested_start_date,
      end_date = requested_end_date,
      due_day = normalized_due_day,
      status = requested_status
  where id = requested_fund_id;

  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;

  -- Jika pos dinonaktifkan (CLOSED), hapus tagihan UNPAID agar tidak muncul sebagai tunggakan/tagihan aktif
  if requested_status = 'CLOSED' then
    delete from public.bills
    where fund_id = requested_fund_id
      and status = 'UNPAID';
    return;
  end if;

  -- Jika pos ACTIVE, sinkronkan nominal dan due_date untuk tagihan yang masih UNPAID
  update public.bills
  set amount_due = requested_amount_per_house,
      due_date = case
        when normalized_due_day is not null and period_key ~ '^\d{4}-\d{2}$'
          then to_date(period_key || '-' || lpad(normalized_due_day::text, 2, '0'), 'YYYY-MM-DD')
        else coalesce(requested_end_date, requested_start_date, due_date)
      end
  where fund_id = requested_fund_id
    and status = 'UNPAID';

  -- Bersihkan tagihan UNPAID di luar rentang aktif
  if requested_start_date is not null then
    delete from public.bills
    where fund_id = requested_fund_id
      and status = 'UNPAID'
      and period_key < to_char(requested_start_date, 'YYYY-MM');
  end if;

  if requested_end_date is not null then
    delete from public.bills
    where fund_id = requested_fund_id
      and status = 'UNPAID'
      and period_key > to_char(requested_end_date, 'YYYY-MM');
  end if;

  -- Terbitkan tagihan periode berjalan jika pos ACTIVE dan masuk jadwal
  if requested_amount_per_house > 0
     and (requested_start_date is null or to_char(requested_start_date, 'YYYY-MM') <= current_period)
     and (requested_end_date is null or to_char(requested_end_date, 'YYYY-MM') >= current_period)
  then
    if requested_type = 'RECURRING' then
      computed_due_date := to_date(
        current_period || '-' || lpad(normalized_due_day::text, 2, '0'),
        'YYYY-MM-DD'
      );
      insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
      select requested_fund_id, h.id, current_period, requested_amount_per_house, computed_due_date
      from public.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do nothing;
    else
      event_period := coalesce(to_char(requested_start_date, 'YYYY-MM'), current_period);
      computed_due_date := coalesce(requested_end_date, requested_start_date);
      insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
      select requested_fund_id, h.id, event_period, requested_amount_per_house, computed_due_date
      from public.houses h
      where h.is_active
      on conflict (fund_id, house_id, period_key) do nothing;
    end if;
  end if;
end;
$$;

-- ─── 3. Perbarui sync_resident_bills (hanya pos ACTIVE) ──────────────────────
create or replace function public.sync_resident_bills()
returns void
language plpgsql
security definer
set search_path = 'public'
as $$
declare
  resident_house_id bigint;
  current_period text := to_char(now(), 'YYYY-MM');
begin
  if not public.has_menu_permission('bills', 'view') then
    return;
  end if;

  select w.house_id into resident_house_id
  from public.users u
  join public.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if resident_house_id is not null then
    -- Pos RECURRING aktif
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

    -- Pos EVENT aktif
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
        select 1 from public.bills b
        where b.fund_id = f.id and b.house_id = resident_house_id
      )
    on conflict (fund_id, house_id, period_key) do nothing;
  end if;
end;
$$;

-- Bersihkan juga tagihan UNPAID dari pos yang saat ini sudah berstatus CLOSED
delete from public.bills b
using public.finance_funds f
where f.id = b.fund_id
  and f.status = 'CLOSED'
  and b.status = 'UNPAID';

-- ─── 4. Grants ───────────────────────────────────────────────────────────────
grant execute on function public.create_fund(text, text, bigint, text, date, date, smallint, text) to authenticated;
grant execute on function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) to authenticated;
grant execute on function public.sync_resident_bills() to authenticated;

revoke all on function public.create_fund(text, text, bigint, text, date, date, smallint, text) from public;
revoke all on function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) from public;
revoke all on function public.sync_resident_bills() from public;
