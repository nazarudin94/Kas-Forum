-- Migration: Menambahkan due_day pada finance_funds, due_date pada bills,
-- serta otomasi pembuatan tagihan bulanan berjadwal
-- Dibuat: 2026-11-27

-- ─── 1. Tambah kolom due_day pada finance_funds ──────────────────────────────
alter table public.finance_funds
  add column if not exists due_day smallint check (due_day between 1 and 28) default 10;

-- ─── 2. Tambah kolom due_date pada bills ─────────────────────────────────────
alter table public.bills
  add column if not exists due_date date;

-- Isi due_date untuk tagihan yang sudah ada berdasarkan period_key (YYYY-MM) + default tgl 10
update public.bills b
set due_date = to_date(b.period_key || '-10', 'YYYY-MM-DD')
where b.due_date is null;

-- ─── 3. Update create_fund dengan parameter due_day & end_date ───────────────
drop function if exists public.create_fund(text, text, bigint, text, date);

create or replace function public.create_fund(
  requested_name text,
  requested_type text,
  requested_amount_per_house bigint,
  requested_description text default null,
  requested_start_date date default null,
  requested_end_date date default null,
  requested_due_day smallint default 10
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_id bigint;
begin
  if not public.has_menu_permission('funds', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  if requested_type not in ('RECURRING', 'EVENT') or requested_amount_per_house < 0 then
    raise exception 'Jenis atau nominal pos keuangan tidak valid.';
  end if;
  if requested_due_day is not null and (requested_due_day < 1 or requested_due_day > 28) then
    raise exception 'Tanggal jatuh tempo harus antara 1 sampai 28.';
  end if;

  insert into public.finance_funds (
    name, type, amount_per_house, description, start_date, end_date, due_day, created_by
  ) values (
    trim(requested_name), requested_type, requested_amount_per_house,
    nullif(trim(requested_description), ''), requested_start_date, requested_end_date,
    case when requested_type = 'RECURRING' then coalesce(requested_due_day, 10) else null end,
    auth.uid()
  ) returning id into new_id;
  return new_id;
end;
$$;

-- ─── 4. Update update_fund dengan parameter due_day & end_date ───────────────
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

  if requested_due_day is not null and (requested_due_day < 1 or requested_due_day > 28) then
    raise exception 'Tanggal jatuh tempo harus antara 1 sampai 28.';
  end if;

  update public.finance_funds
  set name = trim(requested_name),
      type = requested_type,
      amount_per_house = requested_amount_per_house,
      description = nullif(trim(requested_description), ''),
      start_date = requested_start_date,
      end_date = requested_end_date,
      due_day = case when requested_type = 'RECURRING' then coalesce(requested_due_day, 10) else null end,
      status = requested_status
  where id = requested_fund_id;

  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;
end;
$$;

-- ─── 5. Update generate_bills agar menghitung due_date ────────────────────────
create or replace function public.generate_bills(requested_fund_id bigint, requested_period_key text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  fund_row public.finance_funds%rowtype;
  created_count integer;
  computed_due_date date;
begin
  if not public.has_menu_permission('funds', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  select * into fund_row from public.finance_funds where id = requested_fund_id;
  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;
  if fund_row.status <> 'ACTIVE' then
    raise exception 'Pos keuangan sudah ditutup.';
  end if;

  -- Hitung tanggal jatuh tempo: period_key + due_day
  computed_due_date := to_date(
    trim(requested_period_key) || '-' || lpad(coalesce(fund_row.due_day, 10)::text, 2, '0'),
    'YYYY-MM-DD'
  );

  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select fund_row.id, h.id, trim(requested_period_key), fund_row.amount_per_house, computed_due_date
  from public.houses h
  where h.is_active
  on conflict (fund_id, house_id, period_key) do nothing;

  get diagnostics created_count = row_count;
  return created_count;
end;
$$;

-- ─── 6. Fungsi auto-sync tagihan warga (lazy generation saat warga load bills) ──
create or replace function public.sync_and_get_resident_bills()
returns table (
  id bigint,
  fund_id bigint,
  fund_name text,
  fund_type text,
  period_key text,
  amount_due text,
  status text,
  due_date text,
  paid_at timestamptz,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  resident_house_id bigint;
  current_period text := to_char(now(), 'YYYY-MM');
  first_day_of_month date := to_date(current_period || '-01', 'YYYY-MM-DD');
begin
  if not public.has_menu_permission('bills', 'view') then
    raise exception 'Anda tidak memiliki akses melihat tagihan.';
  end if;

  select warga_row.house_id into resident_house_id
  from public.users u
  join public.warga warga_row on warga_row.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if resident_house_id is not null then
    -- Generate otomatis tagihan bulan berjalan untuk pos rutin aktif yang masih berlaku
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
      and (f.start_date is null or f.start_date <= first_day_of_month)
      and (f.end_date is null or f.end_date >= first_day_of_month)
    on conflict (fund_id, house_id, period_key) do nothing;
  end if;

  -- Kembalikan tagihan milik rumah resident yang periodenya <= bulan berjalan saat ini
  return query
  select b.id,
         b.fund_id,
         f.name as fund_name,
         f.type as fund_type,
         b.period_key,
         b.amount_due::text,
         b.status,
         b.due_date::text,
         b.paid_at,
         b.created_at
  from public.bills b
  join public.finance_funds f on f.id = b.fund_id
  where b.house_id = resident_house_id
    and b.period_key <= current_period
  order by b.due_date desc nulls last, b.created_at desc;
end;
$$;

-- ─── 7. Update save_house_record dengan due_date & filter masa berlaku pos ────
create or replace function public.save_house_record(
  requested_house_id       bigint,
  requested_block_code     text,
  requested_house_number   text,
  requested_head_name      text,
  requested_occupancy_status text default 'OWNER_OCCUPIED'
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_block_code     text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number   text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name      text := trim(coalesce(requested_head_name, ''));
  normalized_occupancy      text := coalesce(requested_occupancy_status, 'OWNER_OCCUPIED');
  normalized_house_code     text;
  saved_house_id            bigint;
  current_period            text := to_char(now(), 'YYYY-MM');
  first_day_of_month        date := to_date(current_period || '-01', 'YYYY-MM-DD');
begin
  if requested_house_id is null then
    if not public.has_menu_permission('arrears', 'create') then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not public.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  if normalized_block_code !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'Kode blok hanya boleh berisi 1 sampai 10 huruf atau angka.';
  end if;
  if normalized_house_number !~ '^[A-Z0-9][A-Z0-9/-]{0,19}$' then
    raise exception 'Nomor rumah tidak valid.';
  end if;
  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi dan maksimal 120 karakter.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED') then
    raise exception 'Status hunian tidak valid. Gunakan OWNER_OCCUPIED atau RENTED.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    insert into public.houses (block_code, house_number, house_code, occupancy_status)
    values (normalized_block_code, normalized_house_number, normalized_house_code, normalized_occupancy)
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);

    -- Auto-mapping tagihan bulan berjalan dengan due_date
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
      and (f.start_date is null or f.start_date <= first_day_of_month)
      and (f.end_date is null or f.end_date >= first_day_of_month)
    on conflict (fund_id, house_id, period_key) do nothing;

  else
    update public.houses
    set block_code       = normalized_block_code,
        house_number     = normalized_house_number,
        house_code       = normalized_house_code,
        occupancy_status = normalized_occupancy
    where id = requested_house_id
    returning id into saved_house_id;

    if saved_house_id is null then
      raise exception 'Data rumah tidak ditemukan.';
    end if;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name)
    on conflict (house_id) do update set head_name = excluded.head_name;
  end if;

  return saved_house_id;
end;
$$;

-- ─── 8. Grants ───────────────────────────────────────────────────────────────
grant execute on function public.create_fund(text, text, bigint, text, date, date, smallint) to authenticated;
grant execute on function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) to authenticated;
grant execute on function public.sync_and_get_resident_bills() to authenticated;

revoke all on function public.create_fund(text, text, bigint, text, date, date, smallint) from public;
revoke all on function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) from public;
revoke all on function public.sync_and_get_resident_bills() from public;
