-- Migration: Berikan hak can_delete untuk menu funds ke role BENDAHARA,
-- dan perbaiki delete_fund agar menghapus tagihan terkait (on delete cascade) jika belum ada transaksi
-- Dibuat: 2026-11-27

-- ─── 1. Berikan permission can_delete untuk role BENDAHARA pada menu funds ───
update public.role_menus rm
set can_delete = true
from public.roles r, public.menus m
where rm.role_id = r.id
  and rm.menu_id = m.id
  and r.role_key = 'BENDAHARA'
  and m.menu_key = 'funds';

-- ─── 2. Perbaiki fungsi delete_fund ──────────────────────────────────────────
create or replace function public.delete_fund(
  requested_fund_id bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  has_payments boolean;
  has_expenses boolean;
begin
  if not public.has_menu_permission('funds', 'delete') then
    raise exception 'Anda tidak memiliki akses untuk menghapus pos keuangan.';
  end if;

  -- Cek apakah sudah ada pembayaran
  select exists (
    select 1 from public.payments where fund_id = requested_fund_id
  ) into has_payments;

  if has_payments then
    raise exception 'Pos keuangan tidak dapat dihapus karena sudah ada riwayat pembayaran warga. Silakan ubah status pos menjadi CLOSED (Ditutup) jika ingin menonaktifkannya.';
  end if;

  -- Cek apakah sudah ada pengeluaran
  select exists (
    select 1 from public.expenses where fund_id = requested_fund_id
  ) into has_expenses;

  if has_expenses then
    raise exception 'Pos keuangan tidak dapat dihapus karena sudah ada riwayat pengeluaran kas. Silakan ubah status pos menjadi CLOSED (Ditutup) jika ingin menonaktifkannya.';
  end if;

  -- Hapus tagihan yang terkait pos ini (karena belum ada pembayaran apapun)
  delete from public.bills where fund_id = requested_fund_id;

  -- Hapus pos keuangan
  delete from public.finance_funds where id = requested_fund_id;

  if not found then
    raise exception 'Pos keuangan tidak ditemukan.';
  end if;
end;
$$;

grant execute on function public.delete_fund(bigint) to authenticated;
revoke all on function public.delete_fund(bigint) from public;
