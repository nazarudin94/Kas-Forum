-- Migration: CRUD untuk finance_funds dan auto-mapping tagihan saat warga/rumah ditambahkan
-- Dibuat: 2026-11-27

-- ─── 1. RPC update_fund ──────────────────────────────────────────────────────
create or replace function public.update_fund(
  requested_fund_id bigint,
  requested_name text,
  requested_type text,
  requested_amount_per_house bigint,
  requested_description text default null,
  requested_start_date date default null,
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

  update public.finance_funds
  set name = trim(requested_name),
      type = requested_type,
      amount_per_house = requested_amount_per_house,
      description = nullif(trim(requested_description), ''),
      start_date = requested_start_date,
      status = requested_status
  where id = requested_fund_id;

  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;
end;
$$;

-- ─── 2. RPC delete_fund ──────────────────────────────────────────────────────
create or replace function public.delete_fund(
  requested_fund_id bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  has_transactions boolean;
begin
  if not public.has_menu_permission('funds', 'delete') then
    raise exception 'Anda tidak memiliki akses untuk menghapus pos keuangan.';
  end if;

  -- Cek apakah sudah ada pembayaran atau pengeluaran terkait
  select exists (
    select 1 from public.payments where fund_id = requested_fund_id
    union
    select 1 from public.expenses where fund_id = requested_fund_id
  ) into has_transactions;

  if has_transactions then
    raise exception 'Pos keuangan tidak dapat dihapus karena sudah memiliki riwayat transaksi (pembayaran/pengeluaran). Ubah status menjadi CLOSED jika ingin menonaktifkannya.';
  end if;

  -- Hapus tagihan yang belum pernah ada transaksi jika ada
  delete from public.bills where fund_id = requested_fund_id;

  -- Hapus pos keuangan
  delete from public.finance_funds where id = requested_fund_id;

  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;
end;
$$;

-- ─── 3. Update save_house_record untuk auto-mapping tagihan periode berjalan ───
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
  -- Validasi permission
  if requested_house_id is null then
    if not public.has_menu_permission('arrears', 'create') then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not public.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  -- Validasi format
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
    -- INSERT rumah baru
    insert into public.houses (block_code, house_number, house_code, occupancy_status)
    values (normalized_block_code, normalized_house_number, normalized_house_code, normalized_occupancy)
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);

    -- Auto-mapping tagihan: generate tagihan untuk semua pos rutin yang ACTIVE
    -- pada periode bulan berjalan (format YYYY-MM)
    insert into public.bills (fund_id, house_id, period_key, amount_due)
    select f.id, saved_house_id, current_period, f.amount_per_house
    from public.finance_funds f
    where f.status = 'ACTIVE'
      and f.type = 'RECURRING'
      and f.amount_per_house > 0
    on conflict (fund_id, house_id, period_key) do nothing;

  else
    -- UPDATE rumah yang sudah ada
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

-- ─── 4. Grant permission ──────────────────────────────────────────────────────
grant execute on function public.update_fund(bigint, text, text, bigint, text, date, text) to authenticated;
grant execute on function public.delete_fund(bigint) to authenticated;
revoke all on function public.update_fund(bigint, text, text, bigint, text, date, text) from public;
revoke all on function public.delete_fund(bigint) from public;
