begin;

insert into public.houses (block_code, house_number, house_code, occupancy_status, is_active)
values
  ('DEMO', '01', 'DEMO-01', 'OWNER_OCCUPIED', true),
  ('DEMO', '02', 'DEMO-02', 'RENTED', true),
  ('DEMO', '03', 'DEMO-03', 'VACANT', true)
on conflict (house_code) do nothing;

insert into public.warga (house_id, head_name)
select h.id, demo.head_name
from (values
  ('DEMO-01', 'Warga Demo 01'),
  ('DEMO-02', 'Warga Demo 02'),
  ('DEMO-03', 'Rumah Kosong Demo')
) as demo(house_code, head_name)
join public.houses h on h.house_code = demo.house_code
where not exists (
  select 1 from public.warga w where w.house_id = h.id
);

insert into public.finance_funds (
  name, type, amount_per_house, description, start_date, due_day, status
)
select
  'DEMO - Iuran Lingkungan',
  'RECURRING',
  25000,
  'Data contoh lokal; bukan transaksi nyata.',
  current_date,
  10,
  'ACTIVE'
where not exists (
  select 1
  from public.finance_funds f
  where f.name = 'DEMO - Iuran Lingkungan'
    and f.description = 'Data contoh lokal; bukan transaksi nyata.'
);

insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
select
  f.id,
  h.id,
  to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM'),
  f.amount_per_house,
  to_date(
    to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM')
      || '-' || lpad(coalesce(f.due_day, 10)::text, 2, '0'),
    'YYYY-MM-DD'
  )
from public.finance_funds f
cross join public.houses h
where f.name = 'DEMO - Iuran Lingkungan'
  and f.description = 'Data contoh lokal; bukan transaksi nyata.'
  and h.block_code = 'DEMO'
  and h.occupancy_status <> 'VACANT'
on conflict (fund_id, house_id, period_key) do nothing;

insert into public.ronda_schedules (day_key, day_label, house_id, notes)
select demo.day_key, demo.day_label, h.id, 'Jadwal contoh lokal.'
from (values
  ('SENIN', 'Malam Senin', 'DEMO-01'),
  ('SELASA', 'Malam Selasa', 'DEMO-02')
) as demo(day_key, day_label, house_code)
join public.houses h on h.house_code = demo.house_code
on conflict (day_key, house_id) do nothing;

commit;
