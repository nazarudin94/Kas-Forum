-- Selaraskan public.save_house_record dengan parameter ke-6 requested_owner_phone yang dipakai frontend.
-- Juga menghapus overload 5 parameter agar PostgREST tidak pernah bingung memilih signature.

drop function if exists public.save_house_record(bigint, text, text, text, text);

create or replace function public.save_house_record(
  requested_house_id bigint,
  requested_block_code text,
  requested_house_number text,
  requested_head_name text default null,
  requested_occupancy_status text default 'OWNER_OCCUPIED',
  requested_owner_phone text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
set timezone = 'Asia/Jakarta'
as $$
declare
  normalized_block_code text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name text := coalesce(nullif(trim(coalesce(requested_head_name, '')), ''), 'Belum diisi');
  normalized_occupancy text := coalesce(requested_occupancy_status, 'OWNER_OCCUPIED');
  normalized_owner_phone text := case
    when normalized_occupancy = 'RENTED' then nullif(trim(coalesce(requested_owner_phone, '')), '')
    else null
  end;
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
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED', 'VACANT') then
    raise exception 'Status hunian tidak valid. Gunakan OWNER_OCCUPIED, RENTED, atau VACANT.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    insert into public.houses (block_code, house_number, house_code, occupancy_status, owner_phone)
    values (normalized_block_code, normalized_house_number, normalized_house_code, normalized_occupancy, normalized_owner_phone)
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);

    insert into public.house_claim_codes (house_id, claim_code)
    values (saved_house_id, public.generate_random_claim_code())
    on conflict (house_id) do update
    set claim_code = excluded.claim_code,
        failed_attempts = 0,
        locked_until = null,
        updated_at = now();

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
        occupancy_status = normalized_occupancy,
        owner_phone = normalized_owner_phone
    where id = requested_house_id
    returning id into saved_house_id;

    if saved_house_id is null then
      raise exception 'Data rumah tidak ditemukan.';
    end if;

    update public.warga
    set head_name = normalized_head_name
    where house_id = saved_house_id;
  end if;

  return saved_house_id;
end;
$$;

revoke all on function public.save_house_record(bigint, text, text, text, text, text) from public, anon;
grant execute on function public.save_house_record(bigint, text, text, text, text, text) to authenticated;

notify pgrst, 'reload schema';
