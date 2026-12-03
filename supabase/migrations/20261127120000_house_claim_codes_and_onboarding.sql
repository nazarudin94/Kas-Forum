-- Migration: Sistem Kode Klaim Rumah (Opsi 1 Onboarding Warga Mandiri)
-- 1. Tabel house_claim_codes (terlindungi RLS, dengan rate-limit percobaan)
-- 2. Generator kode klaim 6 karakter & seed otomatis untuk rumah yang belum punya akun
-- 3. Update v_house_arrears agar pengurus bisa melihat kode klaim & status akun
-- 4. Update save_house_record (head_name opsional, otomatis buat kode klaim saat tambah rumah)
-- 5. RPC regenerate_house_claim_code & get_claimable_houses
-- 6. Nonaktifkan paksa must_change_password pada akun existing
-- Dibuat: 2026-11-27

-- ─── 1. Tabel house_claim_codes ──────────────────────────────────────────────
create table if not exists public.house_claim_codes (
  house_id bigint primary key references public.houses(id) on delete cascade,
  claim_code text not null check (claim_code ~ '^[A-HJ-NP-Z2-9]{6}$'),
  failed_attempts integer not null default 0,
  locked_until timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.house_claim_codes enable row level security;

drop policy if exists "claim codes visible only to arrears managers" on public.house_claim_codes;
create policy "claim codes visible only to arrears managers"
on public.house_claim_codes for select to authenticated
using (
  public.has_menu_permission('arrears', 'create')
  or public.has_menu_permission('arrears', 'update')
);

grant select on public.house_claim_codes to authenticated;

-- ─── 2. Helper generator kode klaim 6 karakter ───────────────────────────────
create or replace function public.generate_random_claim_code()
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  output_code text := '';
  idx integer;
begin
  for idx in 1..6 loop
    output_code := output_code || substr(alphabet, floor(random() * length(alphabet) + 1)::integer, 1);
  end loop;
  return output_code;
end;
$$;

-- Helper cek apakah rumah sudah memiliki akun warga terdaftar
create or replace function public.house_has_user_account(target_house_id bigint)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.warga w
    join public.users u on u.warga_id = w.id
    where w.house_id = target_house_id
  )
$$;

grant execute on function public.house_has_user_account(bigint) to authenticated;
revoke all on function public.house_has_user_account(bigint) from public;
revoke all on function public.generate_random_claim_code() from public;

-- Buat kode klaim awal untuk semua rumah yang belum terhubung ke akun warga
insert into public.house_claim_codes (house_id, claim_code)
select h.id, public.generate_random_claim_code()
from public.houses h
where not public.house_has_user_account(h.id)
on conflict (house_id) do nothing;

-- Matikan flag must_change_password lama karena alur ganti password paksa saat login dihapus
update public.users
set must_change_password = false
where must_change_password = true;

alter table public.users
  alter column must_change_password set default false;

-- ─── 3. Perbarui view v_house_arrears ────────────────────────────────────────
drop view if exists public.v_house_arrears;

create or replace view public.v_house_arrears with (security_invoker = true) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       w.head_name,
       cc.claim_code,
       public.house_has_user_account(h.id) as has_account,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from public.houses h
join public.warga w on w.house_id = h.id
left join public.house_claim_codes cc on cc.house_id = h.id
left join public.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.head_name, cc.claim_code;

grant select on public.v_house_arrears to authenticated;

-- ─── 4. Perbarui save_house_record (head_name opsional + auto kode klaim) ────
create or replace function public.save_house_record(
  requested_house_id bigint,
  requested_block_code text,
  requested_house_number text,
  requested_head_name text default null,
  requested_occupancy_status text default 'OWNER_OCCUPIED'
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_block_code text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name text := coalesce(nullif(trim(coalesce(requested_head_name, '')), ''), 'Belum diisi');
  normalized_occupancy text := coalesce(requested_occupancy_status, 'OWNER_OCCUPIED');
  normalized_house_code text;
  saved_house_id bigint;
  current_period text := to_char(now(), 'YYYY-MM');
begin
  if requested_house_id is null then
    if not public.has_menu_permission('arrears', 'create') then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not public.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  if normalized_block_code !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'Kode blok hanya boleh berisi 1 sampai 10 huruf atau angka.';
  end if;
  if normalized_house_number !~ '^[A-Z0-9][A-Z0-9/-]{0,19}$' then
    raise exception 'Nomor rumah tidak valid.';
  end if;
  if length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga maksimal 120 karakter.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED') then
    raise exception 'Status hunian tidak valid. Gunakan OWNER_OCCUPIED atau RENTED.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    insert into public.houses (block_code, house_number, house_code, occupancy_status)
    values (normalized_block_code, normalized_house_number, normalized_house_code, normalized_occupancy)
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);

    -- Buat kode klaim untuk aktivasi mandiri warga
    insert into public.house_claim_codes (house_id, claim_code)
    values (saved_house_id, public.generate_random_claim_code())
    on conflict (house_id) do update
    set claim_code = excluded.claim_code,
        failed_attempts = 0,
        locked_until = null,
        updated_at = now();

    -- Auto-mapping tagihan pos rutin & event aktif di bulan berjalan
    insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
    select f.id,
           saved_house_id,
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

    insert into public.bills (fund_id, house_id, period_key, amount_due, due_date)
    select f.id,
           saved_house_id,
           coalesce(to_char(f.start_date, 'YYYY-MM'), current_period),
           f.amount_per_house,
           coalesce(f.end_date, f.start_date)
    from public.finance_funds f
    where f.status = 'ACTIVE'
      and f.type = 'EVENT'
      and f.amount_per_house > 0
      and (f.start_date is null or to_char(f.start_date, 'YYYY-MM') <= current_period)
      and (f.end_date is null or to_char(f.end_date, 'YYYY-MM') >= current_period)
    on conflict (fund_id, house_id, period_key) do nothing;
  else
    update public.houses
    set block_code = normalized_block_code,
        house_number = normalized_house_number,
        house_code = normalized_house_code,
        occupancy_status = normalized_occupancy
    where id = requested_house_id
    returning id into saved_house_id;

    if saved_house_id is null then
      raise exception 'Data rumah tidak ditemukan.';
    end if;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name)
    on conflict (house_id) do update set head_name = excluded.head_name;
  end if;

  return saved_house_id;
end;
$$;

-- ─── 5. RPC regenerate_house_claim_code (buat baru / reset lupa password) ────
create or replace function public.regenerate_house_claim_code(requested_house_id bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_code text;
begin
  if not public.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk membuat kode klaim.';
  end if;

  if not exists (select 1 from public.houses where id = requested_house_id) then
    raise exception 'Data rumah tidak ditemukan.';
  end if;

  new_code := public.generate_random_claim_code();

  insert into public.house_claim_codes (house_id, claim_code, failed_attempts, locked_until, updated_at)
  values (requested_house_id, new_code, 0, null, now())
  on conflict (house_id) do update
  set claim_code = excluded.claim_code,
      failed_attempts = 0,
      locked_until = null,
      updated_at = now();

  return new_code;
end;
$$;

-- ─── 6. RPC publik get_claimable_houses (tanpa membocorkan kode klaim/PII) ───
create or replace function public.get_claimable_houses()
returns table (
  house_id bigint,
  house_code text,
  block_code text,
  house_number text,
  has_account boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select h.id as house_id,
         h.house_code,
         h.block_code,
         h.house_number,
         public.house_has_user_account(h.id) as has_account
  from public.houses h
  join public.house_claim_codes cc on cc.house_id = h.id
  where h.is_active
  order by h.house_code asc
$$;

grant execute on function public.save_house_record(bigint, text, text, text, text) to authenticated;
grant execute on function public.regenerate_house_claim_code(bigint) to authenticated;
grant execute on function public.get_claimable_houses() to anon, authenticated;

revoke all on function public.save_house_record(bigint, text, text, text, text) from public;
revoke all on function public.regenerate_house_claim_code(bigint) from public;
