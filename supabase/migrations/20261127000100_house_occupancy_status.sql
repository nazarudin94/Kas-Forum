-- Migration: tambah kolom occupancy_status ke tabel houses
-- dan perbarui view v_house_arrears + RPC save_house_record
-- Dibuat: 2026-11-27

-- ─── 1. Tambah kolom occupancy_status ke tabel houses ───────────────────────
alter table public.houses
  add column if not exists occupancy_status text
    not null
    default 'OWNER_OCCUPIED'
    check (occupancy_status in ('OWNER_OCCUPIED', 'RENTED'));

-- ─── 2. Perbarui view v_house_arrears ──────────────────────────────────────
-- Tambahkan kolom occupancy_status ke view yang sudah ada.
-- Drop dulu karena Supabase tidak mendukung ALTER VIEW untuk menambah kolom.
drop view if exists public.v_house_arrears;

create or replace view public.v_house_arrears with (security_invoker = true) as
select h.id                                                                        as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       w.head_name,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING'))                as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from   public.houses h
join   public.warga w  on w.house_id = h.id
left join public.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.head_name;

-- Pastikan grant select pada view baru tetap ada
grant select on public.v_house_arrears to authenticated;

-- ─── 3. Drop fungsi lama (signature berbeda) lalu buat ulang dengan parameter baru ──
-- PostgreSQL tidak mengizinkan ALTER FUNCTION mengubah signature,
-- jadi drop lalu create ulang.
drop function if exists public.save_house_record(bigint, text, text, text);

create or replace function public.save_house_record(
  requested_house_id       bigint,
  requested_block_code     text,
  requested_house_number   text,
  requested_head_name      text,
  requested_occupancy_status text default 'OWNER_OCCUPIED'
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_block_code     text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number   text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name      text := trim(coalesce(requested_head_name, ''));
  normalized_occupancy      text := coalesce(requested_occupancy_status, 'OWNER_OCCUPIED');
  normalized_house_code     text;
  saved_house_id            bigint;
begin
  -- Validasi permission
  if requested_house_id is null then
    if not public.has_menu_permission('arrears', 'create') then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not public.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  -- Validasi format
  if normalized_block_code !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'Kode blok hanya boleh berisi 1 sampai 10 huruf atau angka.';
  end if;
  if normalized_house_number !~ '^[A-Z0-9][A-Z0-9/-]{0,19}$' then
    raise exception 'Nomor rumah tidak valid.';
  end if;
  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi dan maksimal 120 karakter.';
  end if;
  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED') then
    raise exception 'Status hunian tidak valid. Gunakan OWNER_OCCUPIED atau RENTED.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    -- INSERT rumah baru
    insert into public.houses (block_code, house_number, house_code, occupancy_status)
    values (normalized_block_code, normalized_house_number, normalized_house_code, normalized_occupancy)
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);
  else
    -- UPDATE rumah yang sudah ada
    update public.houses
    set block_code       = normalized_block_code,
        house_number     = normalized_house_number,
        house_code       = normalized_house_code,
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

-- ─── 4. Grant ke authenticated ────────────────────────────────────────────────
grant execute on function public.save_house_record(bigint, text, text, text, text) to authenticated;
revoke all    on function public.save_house_record(bigint, text, text, text, text) from public;
