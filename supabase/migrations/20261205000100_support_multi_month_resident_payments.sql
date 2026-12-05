create or replace function public.sync_resident_bills()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  resident_house_id bigint;
  current_month date := date_trunc('month', now() at time zone 'Asia/Jakarta')::date;
  current_period text := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM');
begin
  if not public.has_menu_permission('bills', 'view') then
    return;
  end if;

  resident_house_id := public.current_warga_house_id();
  if resident_house_id is null then
    return;
  end if;

  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         resident_house_id,
         to_char(months.period, 'YYYY-MM'),
         f.amount_per_house,
         to_date(
           to_char(months.period, 'YYYY-MM') || '-' ||
           lpad(coalesce(f.due_day, 10)::text, 2, '0'),
           'YYYY-MM-DD'
         )
  from public.finance_funds f
  join public.houses h on h.id = resident_house_id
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
  on conflict (fund_id, house_id, period_key) do nothing;

  insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
  select f.id,
         resident_house_id,
         coalesce(to_char(f.start_date, 'YYYY-MM'), current_period),
         f.amount_per_house,
         coalesce(f.end_date, f.start_date)
  from public.finance_funds f
  where f.status = 'ACTIVE'
    and f.type = 'EVENT'
    and f.amount_per_house > 0
    and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
    and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    and not exists (
      select 1
      from public.bills b
      where b.fund_id = f.id
        and b.house_id = resident_house_id
    )
  on conflict (fund_id, house_id, period_key) do nothing;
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
        if not found or bill_row.status <> 'UNPAID' or bill_row.amount_due <= 0 then
          raise exception 'Tagihan mendatang sudah berubah status atau tidak dapat dibayar.';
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

create or replace view public.v_house_arrears with (security_invoker = false) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       public.get_house_owner_phone_for_manager(h.id) as owner_phone,
       w.id as warga_id,
       w.head_name,
       coalesce(w.ktp_verified, false) as ktp_verified,
       coalesce(w.kk_verified, false) as kk_verified,
       app_private.get_warga_phone_masked_schema('public', w.id) as phone_masked,
       app_private.get_warga_phone_for_manager_schema('public', w.id) as phone,
       cc.claim_code,
       public.house_has_user_account(h.id) as has_account,
       count(b.id) filter (
         where b.status in ('UNPAID', 'PENDING')
           and b.period_key <= to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM')
       ) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (
         where b.status in ('UNPAID', 'PENDING')
           and b.period_key <= to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM')
       ), 0)::text as outstanding_amount
from public.houses h
join public.warga w on w.house_id = h.id
left join public.house_claim_codes cc on cc.house_id = h.id
left join public.bills b on b.house_id = h.id
where public.has_menu_permission('arrears', 'view')
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code;

grant select on public.v_house_arrears to authenticated;

grant execute on function public.sync_resident_bills() to authenticated;
revoke all on function public.sync_resident_bills() from public;
grant execute on function public.submit_resident_payment_batch(bigint[], jsonb, text, text) to authenticated;
revoke all on function public.submit_resident_payment_batch(bigint[], jsonb, text, text) from public, anon;

do $$
begin
  if to_regclass('dev.bills') is null
     or to_regclass('dev.finance_funds') is null
     or to_regclass('dev.houses') is null
     or to_regclass('dev.users') is null then
    return;
  end if;

  execute replace(
    pg_get_functiondef('public.sync_resident_bills()'::regprocedure),
    'public.',
    'dev.'
  );
  execute replace(
    pg_get_functiondef('public.submit_resident_payment_batch(bigint[],jsonb,text,text)'::regprocedure),
    'public.',
    'dev.'
  );
  execute $view$
    create or replace view dev.v_house_arrears with (security_invoker = false) as
    select h.id as house_id,
           h.house_code,
           h.block_code,
           h.house_number,
           h.is_active,
           h.occupancy_status,
           dev.get_house_owner_phone_for_manager(h.id) as owner_phone,
           w.id as warga_id,
           w.head_name,
           coalesce(w.ktp_verified, false) as ktp_verified,
           coalesce(w.kk_verified, false) as kk_verified,
           app_private.get_warga_phone_masked_schema('dev', w.id) as phone_masked,
           app_private.get_warga_phone_for_manager_schema('dev', w.id) as phone,
           cc.claim_code,
           dev.house_has_user_account(h.id) as has_account,
           count(b.id) filter (
             where b.status in ('UNPAID', 'PENDING')
               and b.period_key <= to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM')
           ) as outstanding_bill_count,
           coalesce(sum(b.amount_due) filter (
             where b.status in ('UNPAID', 'PENDING')
               and b.period_key <= to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM')
           ), 0)::text as outstanding_amount
    from dev.houses h
    join dev.warga w on w.house_id = h.id
    left join dev.house_claim_codes cc on cc.house_id = h.id
    left join dev.bills b on b.house_id = h.id
    where dev.has_menu_permission('arrears', 'view')
    group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
             h.occupancy_status, w.id, w.head_name, w.ktp_verified, w.kk_verified, cc.claim_code
  $view$;

  execute 'grant execute on function dev.sync_resident_bills() to authenticated';
  execute 'revoke all on function dev.sync_resident_bills() from public';
  execute 'grant execute on function dev.submit_resident_payment_batch(bigint[], jsonb, text, text) to authenticated';
  execute 'revoke all on function dev.submit_resident_payment_batch(bigint[], jsonb, text, text) from public, anon';
  execute 'grant select on dev.v_house_arrears to authenticated';
end $$;
