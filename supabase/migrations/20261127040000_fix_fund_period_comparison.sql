-- Migration: Perbaiki validasi tanggal aktif pos iuran bulanan
-- Dibuat: 2026-11-27

-- ─── 1. Perbarui sync_and_get_resident_bills ───────────────────────────────────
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
    -- Generate otomatis tagihan bulan berjalan untuk pos rutin aktif yang masih berlaku di bulan ini
    -- Menggunakan perbandingan string periode 'YYYY-MM' agar tanggal berapa pun diinput tetap berlaku di bulan tersebut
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
  end if;

  -- Kembalikan semua tagihan milik rumah warga yang periodenya sudah berjalan (<= bulan saat ini)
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

-- ─── 2. Perbarui save_house_record ───────────────────────────────────────────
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
      and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
      and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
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

grant execute on function public.sync_and_get_resident_bills() to authenticated;
revoke all on function public.sync_and_get_resident_bills() from public;
