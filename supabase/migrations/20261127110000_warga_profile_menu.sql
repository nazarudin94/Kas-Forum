-- Migration: Tambahkan menu 'Profil saya' (profile) untuk role WARGA
-- beserta kolom nomor telepon opsional dan RPC baca/ubah profil warga sendiri
-- Dibuat: 2026-11-27

-- ─── 1. Kolom nomor telepon opsional pada tabel warga ────────────────────────
alter table public.warga
  add column if not exists phone text;

-- ─── 2. Daftarkan menu 'profile' & berikan akses ke role WARGA ───────────────
insert into public.menus (menu_key, label, path, sort_order)
values ('profile', 'Profil saya', '/dashboard/warga/profile', 35)
on conflict (menu_key) do update
set label = excluded.label,
    path = excluded.path,
    sort_order = excluded.sort_order;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, true, false, true, false
from public.roles r
cross join public.menus m
where r.role_key = 'WARGA'
  and m.menu_key = 'profile'
on conflict (role_id, menu_id) do update
set can_view = excluded.can_view,
    can_update = excluded.can_update;

-- ─── 3. RPC get_warga_profile ────────────────────────────────────────────────
create or replace function public.get_warga_profile()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  result_payload jsonb;
begin
  if not public.has_menu_permission('profile', 'view') then
    raise exception 'Anda tidak memiliki akses ke profil warga.';
  end if;

  select jsonb_build_object(
    'username', u.username,
    'fullName', u.full_name,
    'houseCode', h.house_code,
    'blockCode', h.block_code,
    'houseNumber', h.house_number,
    'headName', w.head_name,
    'occupancyStatus', h.occupancy_status,
    'phone', w.phone,
    'createdAt', u.created_at
  )
  into result_payload
  from public.users u
  join public.warga w on w.id = u.warga_id
  join public.houses h on h.id = w.house_id
  where u.id = auth.uid()
    and u.is_active;

  if result_payload is null then
    raise exception 'Data profil rumah warga tidak ditemukan.';
  end if;

  return result_payload;
end;
$$;

-- ─── 4. RPC update_warga_profile ─────────────────────────────────────────────
create or replace function public.update_warga_profile(
  requested_full_name text,
  requested_head_name text,
  requested_occupancy_status text,
  requested_phone text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_full_name text := trim(coalesce(requested_full_name, ''));
  normalized_head_name text := trim(coalesce(requested_head_name, ''));
  normalized_occupancy text := trim(coalesce(requested_occupancy_status, 'OWNER_OCCUPIED'));
  normalized_phone text := nullif(trim(coalesce(requested_phone, '')), '');
  target_warga_id bigint;
  target_house_id bigint;
begin
  if not public.has_menu_permission('profile', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah profil.';
  end if;

  if normalized_full_name = '' or length(normalized_full_name) > 120 then
    raise exception 'Nama lengkap akun wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi (maksimal 120 karakter).';
  end if;

  if normalized_occupancy not in ('OWNER_OCCUPIED', 'RENTED') then
    raise exception 'Status hunian tidak valid.';
  end if;

  if normalized_phone is not null and normalized_phone !~ '^[0-9+() -]{6,30}$' then
    raise exception 'Format nomor telepon/WhatsApp tidak valid (6–30 digit).';
  end if;

  select u.warga_id, w.house_id
  into target_warga_id, target_house_id
  from public.users u
  join public.warga w on w.id = u.warga_id
  where u.id = auth.uid()
    and u.is_active;

  if target_warga_id is null or target_house_id is null then
    raise exception 'Data warga tidak ditemukan untuk akun ini.';
  end if;

  update public.users
  set full_name = normalized_full_name,
      updated_at = now()
  where id = auth.uid();

  update public.warga
  set head_name = normalized_head_name,
      phone = normalized_phone
  where id = target_warga_id;

  update public.houses
  set occupancy_status = normalized_occupancy
  where id = target_house_id;
end;
$$;

grant execute on function public.get_warga_profile() to authenticated;
grant execute on function public.update_warga_profile(text, text, text, text) to authenticated;

revoke all on function public.get_warga_profile() from public;
revoke all on function public.update_warga_profile(text, text, text, text) from public;
