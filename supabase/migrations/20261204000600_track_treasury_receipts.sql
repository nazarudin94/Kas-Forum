alter table public.payments
  add column treasury_received_at timestamptz,
  add column treasury_received_by uuid references public.users(id) on delete restrict;

create index payments_awaiting_treasury_receipt_idx
  on public.payments (verified_at)
  where status = 'APPROVED' and treasury_received_at is null;

update public.payments p
set treasury_received_by = p.verified_by,
    treasury_received_at = coalesce(p.verified_at, p.created_at)
from public.users u
join public.roles r on r.id = u.role_id
where p.status = 'APPROVED'
  and p.verified_by = u.id
  and r.role_key = 'BENDAHARA';

create or replace function public.review_payment(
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
  payment_row public.payments%rowtype;
  is_main_treasurer boolean;
begin
  if not public.has_menu_permission('review', 'update') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  if requested_action not in ('approve', 'reject') then
    raise exception 'Aksi verifikasi tidak valid.';
  end if;
  if requested_action = 'reject' and length(trim(coalesce(requested_reason, ''))) = 0 then
    raise exception 'Alasan penolakan wajib diisi.';
  end if;

  select exists (
    select 1
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.id = auth.uid()
      and u.is_active
      and r.role_key = 'BENDAHARA'
  ) into is_main_treasurer;

  select * into payment_row
  from public.payments
  where id = requested_payment_id
  for update;

  if not found then
    raise exception 'Pembayaran tidak ditemukan.';
  end if;
  if payment_row.status <> 'PENDING' then
    raise exception 'Pembayaran sudah diverifikasi.';
  end if;

  if payment_row.bill_id is not null then
    update public.bills
    set status = case when requested_action = 'approve' then 'PAID' else 'UNPAID' end,
        paid_at = case when requested_action = 'approve' then now() else null end
    where id = payment_row.bill_id and status = 'PENDING';

    if not found then
      raise exception 'Status tagihan tidak sesuai untuk diverifikasi.';
    end if;
  end if;

  update public.payments
  set status = case when requested_action = 'approve' then 'APPROVED' else 'REJECTED' end,
      reject_reason = case when requested_action = 'reject' then trim(requested_reason) else null end,
      verified_by = auth.uid(),
      verified_at = now(),
      treasury_received_by = case
        when requested_action = 'approve' and is_main_treasurer then auth.uid()
        else null
      end,
      treasury_received_at = case
        when requested_action = 'approve' and is_main_treasurer then now()
        else null
      end
  where id = payment_row.id;
end;
$$;

create or replace function public.record_cash_payment(
  requested_bill_id bigint,
  requested_amount bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill_row public.bills%rowtype;
  is_main_treasurer boolean;
begin
  if not public.has_menu_permission('income', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  select exists (
    select 1
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.id = auth.uid()
      and u.is_active
      and r.role_key = 'BENDAHARA'
  ) into is_main_treasurer;

  select * into bill_row
  from public.bills
  where id = requested_bill_id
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

  insert into public.payments (
    bill_id, house_id, fund_id, amount_paid, payment_method, status,
    submitted_by, verified_by, verified_at, treasury_received_by, treasury_received_at
  ) values (
    bill_row.id, bill_row.house_id, bill_row.fund_id, requested_amount, 'CASH',
    'APPROVED', auth.uid(), auth.uid(), now(),
    case when is_main_treasurer then auth.uid() else null end,
    case when is_main_treasurer then now() else null end
  );
  update public.bills set status = 'PAID', paid_at = now() where id = bill_row.id;
end;
$$;

create or replace function public.record_other_income(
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
  is_main_treasurer boolean;
begin
  if not public.has_menu_permission('income', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;
  if requested_amount <= 0 or requested_method not in ('TRANSFER', 'CASH') then
    raise exception 'Nominal atau metode pemasukan tidak valid.';
  end if;
  if not exists (
    select 1 from public.finance_funds
    where id = requested_fund_id and status = 'ACTIVE'
  ) then
    raise exception 'Pos keuangan tidak ditemukan atau sudah ditutup.';
  end if;

  select exists (
    select 1
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.id = auth.uid()
      and u.is_active
      and r.role_key = 'BENDAHARA'
  ) into is_main_treasurer;

  insert into public.payments (
    fund_id, income_source, amount_paid, payment_method, notes, status,
    submitted_by, verified_by, verified_at, treasury_received_by, treasury_received_at
  ) values (
    requested_fund_id, trim(requested_source), requested_amount, requested_method,
    nullif(trim(requested_notes), ''), 'APPROVED', auth.uid(), auth.uid(), now(),
    case when is_main_treasurer then auth.uid() else null end,
    case when is_main_treasurer then now() else null end
  ) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.confirm_treasury_payment_receipt(requested_payment_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.id = auth.uid()
      and u.is_active
      and r.role_key = 'BENDAHARA'
  ) then
    raise exception 'Hanya Bendahara utama yang dapat mencatat penerimaan kas.';
  end if;

  update public.payments
  set treasury_received_by = auth.uid(),
      treasury_received_at = now()
  where id = requested_payment_id
    and status = 'APPROVED'
    and treasury_received_at is null;

  if not found then
    raise exception 'Pembayaran tidak ditemukan, belum disetujui, atau sudah diterima bendahara.';
  end if;
end;
$$;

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
    'totalExpense', coalesce(sum(total_expense), 0)::text,
    'currentBalance', (coalesce(sum(total_income), 0) - coalesce(sum(total_expense), 0))::text
  )
  from fund_totals
$$;

create or replace view public.v_fund_summary as
select
  f.id as fund_id,
  f.name as fund_name,
  f.type as fund_type,
  f.status as fund_status,
  coalesce((
    select sum(p.amount_paid)
    from public.payments p
    where p.fund_id = f.id
      and p.status = 'APPROVED'
      and p.treasury_received_at is not null
  ), 0)::text as total_income,
  coalesce((
    select sum(e.amount)
    from public.expenses e
    where e.fund_id = f.id and e.status = 'APPROVED'
  ), 0)::text as total_expense,
  (
    coalesce((
      select sum(p.amount_paid)
      from public.payments p
      where p.fund_id = f.id
        and p.status = 'APPROVED'
        and p.treasury_received_at is not null
    ), 0)
    - coalesce((
      select sum(e.amount)
      from public.expenses e
      where e.fund_id = f.id and e.status = 'APPROVED'
    ), 0)
  )::text as current_balance
from public.finance_funds f;

revoke all on function public.confirm_treasury_payment_receipt(bigint) from public, anon;
grant execute on function public.confirm_treasury_payment_receipt(bigint) to authenticated;

notify pgrst, 'reload schema';
