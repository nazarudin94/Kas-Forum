-- Pengaturan dinamis batas bulan pembayaran di muka (prabayar) warga, dikelola oleh Bendahara.

create table if not exists public.payment_settings (
  id smallint primary key default 1 check (id = 1),
  max_prepayment_months integer not null default 12 check (max_prepayment_months between 0 and 24),
  updated_at timestamptz not null default now()
);

alter table public.payment_settings enable row level security;
revoke all on public.payment_settings from public, anon;
grant select, insert, update on public.payment_settings to authenticated, service_role;

drop policy if exists "payment settings visible to authenticated" on public.payment_settings;
create policy "payment settings visible to authenticated"
on public.payment_settings for select to authenticated
using (true);

drop policy if exists "payment settings insert by funds manager" on public.payment_settings;
create policy "payment settings insert by funds manager"
on public.payment_settings for insert to authenticated
with check (
  public.has_menu_permission('funds', 'update')
  or public.has_menu_permission('funds', 'create')
);

drop policy if exists "payment settings update by funds manager" on public.payment_settings;
create policy "payment settings update by funds manager"
on public.payment_settings for update to authenticated
using (
  public.has_menu_permission('funds', 'update')
  or public.has_menu_permission('funds', 'create')
)
with check (
  public.has_menu_permission('funds', 'update')
  or public.has_menu_permission('funds', 'create')
);

insert into public.payment_settings (id, max_prepayment_months)
values (1, 12)
on conflict (id) do nothing;

create or replace function public.get_max_prepayment_months()
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select ps.max_prepayment_months from public.payment_settings ps where ps.id = 1),
    12
  );
$$;

revoke all on function public.get_max_prepayment_months() from public, anon;
grant execute on function public.get_max_prepayment_months() to authenticated;

-- Perbarui submit_resident_payment_batch agar memvalidasi batas prabayar sesuai pengaturan Bendahara.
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
  max_prepayment_months integer := public.get_max_prepayment_months();
  max_future_period text := to_char(
    date_trunc('month', now() at time zone 'Asia/Jakarta') + make_interval(months => max_prepayment_months),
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

  if requested_future_count > 0 and max_prepayment_months <= 0 then
    raise exception 'Pembayaran di muka (prabayar) saat ini dinonaktifkan oleh Bendahara.';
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
      raise exception 'Pembayaran di muka hanya tersedia sampai % bulan ke depan.', max_prepayment_months;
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

grant execute on function public.submit_resident_payment_batch(bigint[], jsonb, text, text) to authenticated;
revoke all on function public.submit_resident_payment_batch(bigint[], jsonb, text, text) from public, anon;

notify pgrst, 'reload schema';
