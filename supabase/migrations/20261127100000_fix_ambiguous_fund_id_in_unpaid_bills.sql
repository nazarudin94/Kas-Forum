-- Migration: Perbaiki column reference "fund_id" is ambiguous pada get_unpaid_bills_for_cash
-- disebabkan nama kolom RETURNS TABLE bentrok dengan ON CONFLICT (fund_id, house_id, period_key)
-- Dibuat: 2026-11-27

create or replace function public.get_unpaid_bills_for_cash()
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
  if not public.has_menu_permission('income', 'view') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  -- Sinkronkan tagihan pos RECURRING aktif untuk seluruh rumah aktif di bulan berjalan
  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         h.id,
         current_period,
         f.amount_per_house,
         to_date(current_period || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'), 'YYYY-MM-DD')
  from public.finance_funds f
  cross join public.houses h
  where f.status = 'ACTIVE'
    and f.type = 'RECURRING'
    and f.amount_per_house > 0
    and h.is_active
    and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
    and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
  on conflict (fund_id, house_id, period_key) do nothing;

  -- Sinkronkan tagihan pos EVENT aktif untuk seluruh rumah aktif
  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         h.id,
         coalesce(to_char(f.start_date, 'YYYY-MM'), current_period),
         f.amount_per_house,
         coalesce(f.end_date, f.start_date)
  from public.finance_funds f
  cross join public.houses h
  where f.status = 'ACTIVE'
    and f.type = 'EVENT'
    and f.amount_per_house > 0
    and h.is_active
    and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
    and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    and not exists (
      select 1 from public.bills existing_b
      where existing_b.fund_id = f.id and existing_b.house_id = h.id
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
  from public.bills b
  join public.houses h on h.id = b.house_id
  join public.warga w on w.house_id = h.id
  join public.finance_funds f on f.id = b.fund_id
  where b.status = 'UNPAID'
    and h.is_active
    and f.status = 'ACTIVE'
    and b.period_key <= current_period
  order by h.house_code asc, b.period_key desc, f.name asc;
end;
$$;

grant execute on function public.get_unpaid_bills_for_cash() to authenticated;
revoke all on function public.get_unpaid_bills_for_cash() from public;
