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
set timezone = 'Asia/Jakarta'
as $$
#variable_conflict use_column
declare
  current_date_local date := now()::date;
  current_period text := to_char(now(), 'YYYY-MM');
  maximum_available_month date := date_trunc('month', now() + interval '10 days')::date;
  maximum_available_period text := to_char(now() + interval '10 days', 'YYYY-MM');
begin
  if not public.has_menu_permission('income', 'view') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         h.id,
         to_char(months.period, 'YYYY-MM'),
         f.amount_per_house,
         to_date(
           to_char(months.period, 'YYYY-MM') || '-' ||
           lpad(coalesce(f.due_day, 10)::text, 2, '0'),
           'YYYY-MM-DD'
         )
  from public.finance_funds f
  cross join public.houses h
  cross join lateral generate_series(
    greatest(
      date_trunc(
        'month',
        coalesce(f.start_date, (f.created_at at time zone 'Asia/Jakarta')::date)
      )::date,
      date_trunc('month', h.created_at at time zone 'Asia/Jakarta')::date
    ),
    least(
      maximum_available_month,
      coalesce(date_trunc('month', f.end_date)::date, maximum_available_month)
    ),
    interval '1 month'
  ) as months(period)
  where f.status = 'ACTIVE'
    and f.type = 'RECURRING'
    and f.amount_per_house > 0
    and h.is_active
  on conflict (fund_id, house_id, period_key) do nothing;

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
      select 1
      from public.bills existing_b
      where existing_b.fund_id = f.id
        and existing_b.house_id = h.id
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
    and b.period_key <= maximum_available_period
    and (
      b.period_key < current_period
      or (
        f.type = 'RECURRING'
        and coalesce(
          b.due_date,
          to_date(
            b.period_key || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'),
            'YYYY-MM-DD'
          )
        ) <= current_date_local + 10
      )
      or (b.period_key = current_period and f.type = 'EVENT')
    )
  order by h.house_code asc, b.period_key desc, f.name asc;
end;
$$;

create or replace function public.record_cash_payment_batch(
  requested_bill_ids bigint[],
  requested_amount bigint
)
returns integer
language plpgsql
security definer
set search_path = ''
set timezone = 'Asia/Jakarta'
as $$
declare
  requested_count integer;
  unique_bill_count integer;
  valid_bill_count integer;
  house_count integer;
  expected_amount numeric;
  current_date_local date := now()::date;
  current_period text := to_char(now(), 'YYYY-MM');
  maximum_available_period text := to_char(now() + interval '10 days', 'YYYY-MM');
  bill_row public.bills%rowtype;
  is_main_treasurer boolean;
begin
  if not public.has_menu_permission('income', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  requested_count := coalesce(array_length(requested_bill_ids, 1), 0);
  if requested_count = 0 or requested_count > 120 then
    raise exception 'Pilih antara 1 sampai 120 tagihan untuk dibayar.';
  end if;
  if requested_amount is null or requested_amount <= 0 then
    raise exception 'Total pembayaran harus positif.';
  end if;

  select count(distinct selected.id)::integer
  into unique_bill_count
  from unnest(requested_bill_ids) as selected(id);
  if unique_bill_count <> requested_count then
    raise exception 'Daftar tagihan tidak valid atau berisi duplikat.';
  end if;

  select exists (
    select 1
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.id = auth.uid()
      and u.is_active
      and r.role_key = 'BENDAHARA'
  ) into is_main_treasurer;

  perform b.id
  from public.bills b
  where b.id = any(requested_bill_ids)
  order by b.id
  for update;

  select count(*)::integer,
         count(distinct b.house_id)::integer,
         coalesce(sum(b.amount_due), 0)
  into valid_bill_count, house_count, expected_amount
  from public.bills b
  join public.houses h on h.id = b.house_id
  join public.finance_funds f on f.id = b.fund_id
  where b.id = any(requested_bill_ids)
    and b.status = 'UNPAID'
    and b.amount_due > 0
    and b.period_key <= maximum_available_period
    and b.period_key >= to_char(
      coalesce(f.start_date, (f.created_at at time zone 'Asia/Jakarta')::date),
      'YYYY-MM'
    )
    and (f.end_date is null or b.period_key <= to_char(f.end_date, 'YYYY-MM'))
    and b.period_key >= to_char(
      date_trunc('month', h.created_at at time zone 'Asia/Jakarta')::date,
      'YYYY-MM'
    )
    and h.is_active
    and f.status = 'ACTIVE'
    and (
      b.period_key < current_period
      or (
        f.type = 'RECURRING'
        and coalesce(
          b.due_date,
          to_date(
            b.period_key || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'),
            'YYYY-MM-DD'
          )
        ) <= current_date_local + 10
      )
      or (b.period_key = current_period and f.type = 'EVENT')
    );

  if valid_bill_count <> requested_count then
    raise exception 'Salah satu tagihan belum masuk periode pembayaran atau sudah berubah status.';
  end if;
  if house_count <> 1 then
    raise exception 'Pembayaran tunai hanya dapat mencakup tagihan dari satu rumah.';
  end if;
  if expected_amount <> requested_amount then
    raise exception 'Total pembayaran harus sesuai dengan jumlah seluruh tagihan.';
  end if;

  for bill_row in
    select b.*
    from public.bills b
    where b.id = any(requested_bill_ids)
    order by b.id
  loop
    insert into public.payments (
      bill_id, house_id, fund_id, amount_paid, payment_method, status,
      submitted_by, verified_by, verified_at, treasury_received_by, treasury_received_at
    ) values (
      bill_row.id, bill_row.house_id, bill_row.fund_id, bill_row.amount_due, 'CASH',
      'APPROVED', auth.uid(), auth.uid(), now(),
      case when is_main_treasurer then auth.uid() else null end,
      case when is_main_treasurer then now() else null end
    );

    update public.bills
    set status = 'PAID', paid_at = now()
    where id = bill_row.id;
  end loop;

  return requested_count;
end;
$$;

grant execute on function public.get_unpaid_bills_for_cash() to authenticated;
revoke all on function public.get_unpaid_bills_for_cash() from public;
grant execute on function public.record_cash_payment_batch(bigint[], bigint) to authenticated;
revoke all on function public.record_cash_payment_batch(bigint[], bigint) from public, anon;
