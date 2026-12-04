-- Migration: Sinkronisasi due_date dan bersihkan tagihan UNPAID yang di luar rentang tanggal aktif pos
-- Dibuat: 2026-11-27

-- ─── 1. Sinkronkan due_date tagihan UNPAID dengan due_day pos saat ini ───────
update public.bills b
set due_date = to_date(b.period_key || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'), 'YYYY-MM-DD')
from public.finance_funds f
where f.id = b.fund_id
  and b.status = 'UNPAID'
  and f.due_day is not null;

-- ─── 2. Hapus tagihan UNPAID yang periodenya sebelum start_date pos ───────────
delete from public.bills b
using public.finance_funds f
where f.id = b.fund_id
  and b.status = 'UNPAID'
  and f.start_date is not null
  and b.period_key < to_char(f.start_date, 'YYYY-MM');

-- ─── 3. Hapus tagihan UNPAID yang periodenya setelah end_date pos ─────────────
delete from public.bills b
using public.finance_funds f
where f.id = b.fund_id
  and b.status = 'UNPAID'
  and f.end_date is not null
  and b.period_key > to_char(f.end_date, 'YYYY-MM');

-- ─── 4. Perbarui update_fund agar otomatis menyinkronkan tagihan UNPAID ────────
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
      due_day = normalized_due_day,
      status = requested_status
  where id = requested_fund_id;

  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;

  -- Sinkronkan due_date tagihan UNPAID jika due_day diubah
  if normalized_due_day is not null then
    update public.bills
    set due_date = to_date(period_key || '-' || lpad(normalized_due_day::text, 2, '0'), 'YYYY-MM-DD')
    where fund_id = requested_fund_id
      and status = 'UNPAID';
  end if;

  -- Bersihkan tagihan UNPAID yang sekarang berada di luar rentang aktif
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
end;
$$;

grant execute on function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) to authenticated;
revoke all on function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) from public;
