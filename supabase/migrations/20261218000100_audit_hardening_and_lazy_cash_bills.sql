-- Audit hardening:
-- 1. Grant can_delete on rbac menu to ADMIN role (matches delete action permission check)
-- 2. Stop eager-inserting 12 months of future bills in get_unpaid_bills_for_cash(); return virtual future rows and lazy-insert on payment
-- 3. Verify future bill amount_due in submit_resident_payment_batch conflict fallback branch

update public.role_menus rm
set can_delete = true
from public.roles r, public.menus m
where rm.role_id = r.id
  and rm.menu_id = m.id
  and r.role_key = 'ADMIN'
  and m.menu_key = 'rbac';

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
  current_month date := date_trunc('month', now())::date;
  current_period text := to_char(now(), 'YYYY-MM');
  maximum_future_month date := (date_trunc('month', now()) + interval '12 months')::date;
  maximum_future_period text := to_char(date_trunc('month', now()) + interval '12 months', 'YYYY-MM');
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
      current_month,
      coalesce(date_trunc('month', f.end_date)::date, current_month)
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
  with combined as (
    select b.id as bill_id,
           h.id as house_id,
           h.house_code,
           w.head_name,
           f.id as fund_id,
           f.name as fund_name,
           f.type as fund_type,
           b.period_key,
           b.amount_due::text as amount_due,
           b.due_date::text as due_date
    from public.bills b
    join public.houses h on h.id = b.house_id
    join public.warga w on w.house_id = h.id
    join public.finance_funds f on f.id = b.fund_id
    where b.status = 'UNPAID'
      and h.is_active
      and f.status = 'ACTIVE'
      and b.period_key <= maximum_future_period
      and (b.period_key <= current_period or f.type = 'RECURRING')

    union all

    select null::bigint as bill_id,
           h.id as house_id,
           h.house_code,
           w.head_name,
           f.id as fund_id,
           f.name as fund_name,
           f.type as fund_type,
           to_char(months.period, 'YYYY-MM') as period_key,
           f.amount_per_house::text as amount_due,
           to_date(
             to_char(months.period, 'YYYY-MM') || '-' ||
             lpad(coalesce(f.due_day, 10)::text, 2, '0'),
             'YYYY-MM-DD'
           )::text as due_date
    from public.finance_funds f
    cross join public.houses h
    join public.warga w on w.house_id = h.id
    cross join lateral generate_series(
      greatest(
        date_trunc(
          'month',
          coalesce(f.start_date, (f.created_at at time zone 'Asia/Jakarta')::date)
        )::date,
        date_trunc('month', h.created_at at time zone 'Asia/Jakarta')::date,
        (current_month + interval '1 month')::date
      ),
      least(
        maximum_future_month,
        coalesce(date_trunc('month', f.end_date)::date, maximum_future_month)
      ),
      interval '1 month'
    ) as months(period)
    where f.status = 'ACTIVE'
      and f.type = 'RECURRING'
      and f.amount_per_house > 0
      and h.is_active
      and not exists (
        select 1
        from public.bills existing_b
        where existing_b.fund_id = f.id
          and existing_b.house_id = h.id
          and existing_b.period_key = to_char(months.period, 'YYYY-MM')
      )
  )
  select c.bill_id,
         c.house_id,
         c.house_code,
         c.head_name,
         c.fund_id,
         c.fund_name,
         c.fund_type,
         c.period_key,
         c.amount_due,
         c.due_date
  from combined c
  order by c.house_code asc, c.period_key desc, c.fund_name asc;
end;
$$;

drop function if exists public.record_cash_payment_batch(bigint[], bigint);

create or replace function public.record_cash_payment_batch(
  requested_bill_ids bigint[] default '{}'::bigint[],
  requested_amount bigint default 0,
  requested_future_bills jsonb default '[]'::jsonb,
  requested_house_id bigint default null
)
returns integer
language plpgsql
security definer
set search_path = ''
set timezone = 'Asia/Jakarta'
as $$
declare
  requested_bill_count integer;
  requested_future_count integer;
  requested_count integer;
  unique_bill_count integer;
  valid_bill_count integer;
  house_count integer;
  target_house_id bigint;
  target_house_created_period text;
  expected_amount numeric := 0;
  existing_expected_amount numeric := 0;
  current_period text := to_char(now(), 'YYYY-MM');
  maximum_future_period text := to_char(date_trunc('month', now()) + interval '12 months', 'YYYY-MM');
  future_item jsonb;
  future_fund_text text;
  future_amount_text text;
  future_period text;
  future_fund_id bigint;
  future_amount bigint;
  future_key text;
  future_keys text[] := '{}'::text[];
  fund_row public.finance_funds%rowtype;
  bill_row public.bills%rowtype;
  due_date date;
  is_main_treasurer boolean;
begin
  if not public.has_menu_permission('income', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  if jsonb_typeof(coalesce(requested_future_bills, '[]'::jsonb)) <> 'array' then
    raise exception 'Daftar tagihan mendatang tidak valid.';
  end if;

  requested_bill_count := coalesce(array_length(requested_bill_ids, 1), 0);
  requested_future_count := jsonb_array_length(coalesce(requested_future_bills, '[]'::jsonb));
  requested_count := requested_bill_count + requested_future_count;
  if requested_count = 0 or requested_count > 120 then
    raise exception 'Pilih antara 1 sampai 120 tagihan untuk dibayar.';
  end if;
  if requested_amount is null or requested_amount <= 0 then
    raise exception 'Total pembayaran harus positif.';
  end if;

  select count(distinct selected.id)::integer
  into unique_bill_count
  from unnest(coalesce(requested_bill_ids, '{}'::bigint[])) as selected(id);
  if unique_bill_count <> requested_bill_count then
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

  if requested_bill_count > 0 then
    perform b.id
    from public.bills b
    where b.id = any(requested_bill_ids)
    order by b.id
    for update;

    select count(*)::integer,
           count(distinct b.house_id)::integer,
           min(b.house_id),
           coalesce(sum(b.amount_due), 0)
    into valid_bill_count, house_count, target_house_id, existing_expected_amount
    from public.bills b
    join public.houses h on h.id = b.house_id
    join public.finance_funds f on f.id = b.fund_id
    where b.id = any(requested_bill_ids)
      and b.status = 'UNPAID'
      and b.amount_due > 0
      and b.period_key <= maximum_future_period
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
      and (b.period_key <= current_period or f.type = 'RECURRING');

    if valid_bill_count <> requested_bill_count then
      raise exception 'Salah satu tagihan sudah berubah status atau tidak dapat dibayar.';
    end if;
    if house_count <> 1 then
      raise exception 'Pembayaran tunai hanya dapat mencakup tagihan dari satu rumah.';
    end if;
    if requested_house_id is not null and target_house_id <> requested_house_id then
      raise exception 'Pembayaran tunai hanya dapat mencakup tagihan dari satu rumah.';
    end if;

    expected_amount := expected_amount + existing_expected_amount;
  else
    target_house_id := requested_house_id;
  end if;

  if requested_future_count > 0 then
    if target_house_id is null then
      raise exception 'Rumah untuk pembayaran prabayar belum dipilih.';
    end if;

    select to_char(date_trunc('month', h.created_at at time zone 'Asia/Jakarta')::date, 'YYYY-MM')
    into target_house_created_period
    from public.houses h
    where h.id = target_house_id
      and h.is_active
    for share;

    if not found then
      raise exception 'Rumah tidak ditemukan atau tidak aktif.';
    end if;

    for future_item in
      select item.value
      from jsonb_array_elements(coalesce(requested_future_bills, '[]'::jsonb)) as item(value)
    loop
      if jsonb_typeof(future_item) <> 'object' then
        raise exception 'Daftar tagihan mendatang tidak valid.';
      end if;

      future_fund_text := future_item ->> 'fundId';
      future_amount_text := future_item ->> 'amountDue';
      future_period := future_item ->> 'periodKey';
      if coalesce(future_fund_text, '') !~ '^[1-9][0-9]{0,17}$'
         or coalesce(future_amount_text, '') !~ '^[1-9][0-9]{0,18}$'
         or coalesce(future_period, '') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
        raise exception 'Tagihan mendatang tidak valid.';
      end if;

      future_fund_id := future_fund_text::bigint;
      future_amount := future_amount_text::bigint;
      future_key := future_fund_id::text || ':' || future_period;
      if future_key = any(future_keys) then
        raise exception 'Daftar tagihan mendatang berisi duplikat.';
      end if;
      future_keys := array_append(future_keys, future_key);

      if future_period <= current_period or future_period > maximum_future_period then
        raise exception 'Pembayaran di muka hanya tersedia sampai 12 bulan ke depan.';
      end if;
      if future_period < target_house_created_period then
        raise exception 'Periode tagihan mendatang tidak berlaku untuk rumah ini.';
      end if;

      select * into fund_row
      from public.finance_funds
      where id = future_fund_id
        and status = 'ACTIVE'
        and type = 'RECURRING'
        and amount_per_house > 0
      for share;

      if not found then
        raise exception 'Pos iuran untuk tagihan mendatang tidak ditemukan atau tidak aktif.';
      end if;

      if future_period < to_char(
           coalesce(fund_row.start_date, (fund_row.created_at at time zone 'Asia/Jakarta')::date),
           'YYYY-MM'
         )
         or (
           fund_row.end_date is not null
           and future_period > to_char(fund_row.end_date, 'YYYY-MM')
         ) then
        raise exception 'Pos iuran tidak berlaku pada periode yang dipilih.';
      end if;
    end loop;
  end if;

  if requested_bill_count > 0 then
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
  end if;

  if requested_future_count > 0 then
    for future_item in
      select item.value
      from jsonb_array_elements(coalesce(requested_future_bills, '[]'::jsonb)) as item(value)
      order by (item.value ->> 'fundId')::bigint, item.value ->> 'periodKey'
    loop
      future_fund_id := (future_item ->> 'fundId')::bigint;
      future_amount := (future_item ->> 'amountDue')::bigint;
      future_period := future_item ->> 'periodKey';

      select * into fund_row
      from public.finance_funds
      where id = future_fund_id
        and status = 'ACTIVE'
        and type = 'RECURRING'
      for share;

      select * into bill_row
      from public.bills
      where fund_id = future_fund_id
        and house_id = target_house_id
        and period_key = future_period
      for update;

      if found then
        if bill_row.status <> 'UNPAID' or bill_row.amount_due <> future_amount then
          raise exception 'Tagihan mendatang berubah status atau nominal. Muat ulang daftar tagihan.';
        end if;
      else
        if fund_row.amount_per_house <> future_amount then
          raise exception 'Nominal tagihan berubah. Muat ulang daftar tagihan.';
        end if;
        due_date := to_date(
          future_period || '-' || lpad(coalesce(fund_row.due_day, 10)::text, 2, '0'),
          'YYYY-MM-DD'
        );
        insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
        values (
          future_fund_id,
          target_house_id,
          future_period,
          fund_row.amount_per_house,
          due_date
        )
        on conflict (fund_id, house_id, period_key) do nothing
        returning * into bill_row;

        if not found then
          select * into bill_row
          from public.bills
          where fund_id = future_fund_id
            and house_id = target_house_id
            and period_key = future_period
          for update;
          if not found or bill_row.status <> 'UNPAID' or bill_row.amount_due <= 0 or bill_row.amount_due <> future_amount then
            raise exception 'Tagihan mendatang sudah berubah status atau nominal. Muat ulang daftar tagihan.';
          end if;
        end if;
      end if;

      expected_amount := expected_amount + bill_row.amount_due;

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
  end if;

  if expected_amount <> requested_amount then
    raise exception 'Total pembayaran harus sesuai dengan jumlah seluruh tagihan.';
  end if;

  return requested_count;
end;
$$;

create or replace function public.submit_resident_payment_batch(
  requested_bill_ids bigint[] default '{}'::bigint[],
  requested_future_bills jsonb default '[]'::jsonb,
  requested_proof_url text default null,
  requested_notes text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  resident_house_id bigint;
  requested_bill_count integer;
  requested_future_count integer;
  requested_count integer;
  unique_bill_count integer;
  valid_bill_count integer;
  current_period text := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM');
  max_future_period text := to_char(
    date_trunc('month', now() at time zone 'Asia/Jakarta') + interval '12 months',
    'YYYY-MM'
  );
  future_item jsonb;
  future_fund_text text;
  future_amount_text text;
  future_period text;
  future_fund_id bigint;
  future_amount bigint;
  future_key text;
  future_keys text[] := '{}'::text[];
  fund_row public.finance_funds%rowtype;
  bill_row public.bills%rowtype;
  due_date date;
begin
  if not public.has_menu_permission('bills', 'create') then
    raise exception 'Anda tidak memiliki akses.';
  end if;

  resident_house_id := public.current_warga_house_id();
  if resident_house_id is null then
    raise exception 'Akun warga belum terhubung ke rumah.';
  end if;

  if jsonb_typeof(coalesce(requested_future_bills, '[]'::jsonb)) <> 'array' then
    raise exception 'Daftar tagihan mendatang tidak valid.';
  end if;

  requested_bill_count := coalesce(array_length(requested_bill_ids, 1), 0);
  requested_future_count := jsonb_array_length(coalesce(requested_future_bills, '[]'::jsonb));
  requested_count := requested_bill_count + requested_future_count;
  if requested_count = 0 then
    raise exception 'Pilih setidaknya satu tagihan.';
  end if;
  if requested_count > 120 then
    raise exception 'Maksimal 120 tagihan dapat diajukan sekaligus.';
  end if;

  select count(distinct selected.id)::integer
  into unique_bill_count
  from unnest(coalesce(requested_bill_ids, '{}'::bigint[])) as selected(id);
  if unique_bill_count <> requested_bill_count then
    raise exception 'Daftar tagihan tidak valid.';
  end if;

  if length(coalesce(requested_proof_url, '')) > 1024
     or length(coalesce(requested_notes, '')) > 255 then
    raise exception 'Bukti atau catatan pembayaran tidak valid.';
  end if;

  for future_item in
    select item.value
    from jsonb_array_elements(coalesce(requested_future_bills, '[]'::jsonb)) as item(value)
  loop
    if jsonb_typeof(future_item) <> 'object' then
      raise exception 'Daftar tagihan mendatang tidak valid.';
    end if;

    future_fund_text := future_item ->> 'fundId';
    future_amount_text := future_item ->> 'amountDue';
    future_period := future_item ->> 'periodKey';
    if coalesce(future_fund_text, '') !~ '^[1-9][0-9]{0,17}$'
       or coalesce(future_amount_text, '') !~ '^[1-9][0-9]{0,18}$'
       or coalesce(future_period, '') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
      raise exception 'Tagihan mendatang tidak valid.';
    end if;

    future_fund_id := future_fund_text::bigint;
    future_amount := future_amount_text::bigint;
    future_key := future_fund_id::text || ':' || future_period;
    if future_key = any(future_keys) then
      raise exception 'Daftar tagihan mendatang berisi duplikat.';
    end if;
    future_keys := array_append(future_keys, future_key);

    if future_period <= current_period or future_period > max_future_period then
      raise exception 'Pembayaran di muka hanya tersedia sampai 12 bulan ke depan.';
    end if;

    select * into fund_row
    from public.finance_funds
    where id = future_fund_id
      and status = 'ACTIVE'
      and type = 'RECURRING'
      and amount_per_house > 0
    for share;

    if not found then
      raise exception 'Pos iuran untuk tagihan mendatang tidak ditemukan atau tidak aktif.';
    end if;

    if future_period < to_char(
         coalesce(fund_row.start_date, (fund_row.created_at at time zone 'Asia/Jakarta')::date),
         'YYYY-MM'
       )
       or (
         fund_row.end_date is not null
         and future_period > to_char(fund_row.end_date, 'YYYY-MM')
       ) then
      raise exception 'Pos iuran tidak berlaku pada periode yang dipilih.';
    end if;
  end loop;

  perform b.id
  from public.bills b
  where b.id = any(coalesce(requested_bill_ids, '{}'::bigint[]))
    and b.house_id = resident_house_id
  order by b.id
  for update;

  select count(*)::integer
  into valid_bill_count
  from public.bills b
  join public.finance_funds f on f.id = b.fund_id
  where b.id = any(coalesce(requested_bill_ids, '{}'::bigint[]))
    and b.house_id = resident_house_id
    and b.status = 'UNPAID'
    and f.status = 'ACTIVE'
    and b.period_key <= current_period
    and (f.type = 'RECURRING' or b.period_key = current_period)
    and b.amount_due > 0;

  if valid_bill_count <> requested_bill_count then
    raise exception 'Salah satu tagihan sudah berubah status atau tidak dapat dibayar.';
  end if;

  for bill_row in
    select b.*
    from public.bills b
    where b.id = any(coalesce(requested_bill_ids, '{}'::bigint[]))
    order by b.id
  loop
    insert into public.payments (
      bill_id, house_id, fund_id, amount_paid, payment_method, proof_url,
      notes, status, submitted_by
    ) values (
      bill_row.id, resident_house_id, bill_row.fund_id, bill_row.amount_due,
      'TRANSFER', nullif(requested_proof_url, ''), nullif(requested_notes, ''),
      'PENDING', auth.uid()
    );

    update public.bills
    set status = 'PENDING'
    where id = bill_row.id;
  end loop;

  for future_item in
    select item.value
    from jsonb_array_elements(coalesce(requested_future_bills, '[]'::jsonb)) as item(value)
    order by (item.value ->> 'fundId')::bigint, item.value ->> 'periodKey'
  loop
    future_fund_id := (future_item ->> 'fundId')::bigint;
    future_amount := (future_item ->> 'amountDue')::bigint;
    future_period := future_item ->> 'periodKey';

    select * into fund_row
    from public.finance_funds
    where id = future_fund_id
      and status = 'ACTIVE'
      and type = 'RECURRING'
    for share;

    select * into bill_row
    from public.bills
    where fund_id = future_fund_id
      and house_id = resident_house_id
      and period_key = future_period
    for update;

    if found then
      if bill_row.status <> 'UNPAID' or bill_row.amount_due <> future_amount then
        raise exception 'Tagihan mendatang berubah status atau nominal. Muat ulang pilihan dan sesuaikan transfer.';
      end if;
    else
      if fund_row.amount_per_house <> future_amount then
        raise exception 'Nominal tagihan berubah. Muat ulang pilihan dan sesuaikan transfer.';
      end if;
      due_date := to_date(
        future_period || '-' || lpad(coalesce(fund_row.due_day, 10)::text, 2, '0'),
        'YYYY-MM-DD'
      );
      insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
      values (
        future_fund_id,
        resident_house_id,
        future_period,
        fund_row.amount_per_house,
        due_date
      )
      on conflict (fund_id, house_id, period_key) do nothing
      returning * into bill_row;

      if not found then
        select * into bill_row
        from public.bills
        where fund_id = future_fund_id
          and house_id = resident_house_id
          and period_key = future_period
        for update;
        if not found or bill_row.status <> 'UNPAID' or bill_row.amount_due <= 0 or bill_row.amount_due <> future_amount then
          raise exception 'Tagihan mendatang sudah berubah status atau nominal. Muat ulang pilihan dan sesuaikan transfer.';
        end if;
      end if;
    end if;

    insert into public.payments (
      bill_id, house_id, fund_id, amount_paid, payment_method, proof_url,
      notes, status, submitted_by
    ) values (
      bill_row.id, resident_house_id, bill_row.fund_id, bill_row.amount_due,
      'TRANSFER', nullif(requested_proof_url, ''), nullif(requested_notes, ''),
      'PENDING', auth.uid()
    );

    update public.bills
    set status = 'PENDING'
    where id = bill_row.id;
  end loop;

  return requested_count;
end;
$$;

revoke all on function public.get_unpaid_bills_for_cash() from public, anon;
grant execute on function public.get_unpaid_bills_for_cash() to authenticated;

revoke all on function public.record_cash_payment_batch(bigint[], bigint, jsonb, bigint) from public, anon;
grant execute on function public.record_cash_payment_batch(bigint[], bigint, jsonb, bigint) to authenticated;

revoke all on function public.submit_resident_payment_batch(bigint[], jsonb, text, text) from public, anon;
grant execute on function public.submit_resident_payment_batch(bigint[], jsonb, text, text) to authenticated;

notify pgrst, 'reload schema';
