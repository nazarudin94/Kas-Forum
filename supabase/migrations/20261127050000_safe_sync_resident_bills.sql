-- Migration: Buat sync_resident_bills yang idempoten dan aman
-- Dibuat: 2026-11-27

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
end;
$$;

grant execute on function public.sync_resident_bills() to authenticated;
revoke all on function public.sync_resident_bills() from public;
