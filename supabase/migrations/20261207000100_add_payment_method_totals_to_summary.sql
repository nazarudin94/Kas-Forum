create or replace function public.get_public_finance_summary()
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
      coalesce(sum(p.amount_paid) filter (
        where p.status = 'APPROVED' and p.treasury_received_at is not null
      ), 0) as total_income,
      coalesce(sum(p.amount_paid) filter (
        where p.status = 'APPROVED'
          and p.treasury_received_at is not null
          and p.payment_method = 'CASH'
      ), 0) as total_cash,
      coalesce(sum(p.amount_paid) filter (
        where p.status = 'APPROVED'
          and p.treasury_received_at is not null
          and p.payment_method = 'TRANSFER'
      ), 0) as total_transfer,
      coalesce((
        select sum(e.amount)
        from public.expenses e
        where e.fund_id = f.id and e.status = 'APPROVED'
      ), 0) as total_expense
    from public.finance_funds f
    left join public.payments p on p.fund_id = f.id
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
    'totalCash', coalesce(sum(total_cash), 0)::text,
    'totalTransfer', coalesce(sum(total_transfer), 0)::text,
    'totalExpense', coalesce(sum(total_expense), 0)::text,
    'currentBalance', (coalesce(sum(total_income), 0) - coalesce(sum(total_expense), 0))::text
  )
  from fund_totals
$$;
