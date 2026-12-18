create or replace function public.record_cash_payment_batch(
  requested_bill_ids bigint[],
  requested_amount bigint
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  requested_count integer;
  unique_bill_count integer;
  valid_bill_count integer;
  house_count integer;
  expected_amount numeric;
  current_period text := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM');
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
  if requested_amount <= 0 then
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
    and b.period_key <= current_period
    and h.is_active
    and f.status = 'ACTIVE';

  if valid_bill_count <> requested_count then
    raise exception 'Salah satu tagihan sudah berubah status atau tidak dapat dibayar.';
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

grant execute on function public.record_cash_payment_batch(bigint[], bigint) to authenticated;
revoke all on function public.record_cash_payment_batch(bigint[], bigint) from public, anon;
