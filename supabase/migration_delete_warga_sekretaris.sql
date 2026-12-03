-- =========================================================================
-- Legacy dual-schema script. Do not reapply in the current public-only workflow.

-- MIGRASI: Fitur Hapus Warga pada Sekretaris (Schema dev & public)
-- =========================================================================
-- 1. Pastikan role SEKRETARIS memiliki izin penuh (view, create, update, delete)
--    pada menu 'arrears' (Administrasi warga) di schema dev maupun public.
-- 2. Buat RPC delete_warga_record(requested_house_id, requested_delete_house)
--    di schema dev dan public (100% terisolasi per schema):
--    - Mode requested_delete_house = false:
--      Hapus data penghuni/warga (akun login, no HP terenkripsi, status KTP/KK),
--      kosongkan rumah menjadi 'Belum diisi' / VACANT, dan terbitkan kode klaim baru
--      agar rumah siap diaktivasi ulang oleh warga baru.
--    - Mode requested_delete_house = true:
--      Hapus permanen data warga beserta nomor rumah, tagihan belum lunas,
--      jadwal ronda, dan kode klaim dari sistem (tanpa mengganggu kas yang sudah APPROVED).
-- =========================================================================

-- 1. Pastikan Hak Akses Delete Menu 'arrears' Aktif untuk SEKRETARIS & KETUA (dev & public)
insert into dev.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, true, true, true, true
from dev.roles r
cross join dev.menus m
where r.role_key in ('SEKRETARIS', 'KETUA')
  and m.menu_key = 'arrears'
on conflict (role_id, menu_id) do update set
  can_view = true,
  can_create = true,
  can_update = true,
  can_delete = true;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, true, true, true, true
from public.roles r
cross join public.menus m
where r.role_key in ('SEKRETARIS', 'KETUA')
  and m.menu_key = 'arrears'
on conflict (role_id, menu_id) do update set
  can_view = true,
  can_create = true,
  can_update = true,
  can_delete = true;

-- =========================================================================
-- 2. RPC dev.delete_warga_record (Khusus Schema dev)
-- =========================================================================
create or replace function dev.delete_warga_record(
  requested_house_id bigint,
  requested_delete_house boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_id uuid := auth.uid();
  target_house record;
  target_warga record;
  target_user_ids uuid[];
  uid uuid;
  new_code text;
begin
  if caller_id is null then
    raise exception 'Sesi login tidak ditemukan.';
  end if;

  if not (
    dev.has_menu_permission('arrears', 'delete')
    or dev.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')
  ) then
    raise exception 'Anda tidak memiliki akses untuk menghapus data warga.';
  end if;

  if requested_house_id is null or requested_house_id <= 0 then
    raise exception 'Pilih data rumah/warga yang valid.';
  end if;

  select id, house_code into target_house
  from dev.houses
  where id = requested_house_id
  for update;

  if target_house.id is null then
    raise exception 'Data rumah tidak ditemukan.';
  end if;

  select id, head_name into target_warga
  from dev.warga
  where house_id = target_house.id
  for update;

  if target_warga.id is not null then
    select array_agg(id) into target_user_ids
    from dev.users
    where warga_id = target_warga.id;
  end if;

  if target_user_ids is not null and caller_id = any(target_user_ids) then
    raise exception 'Anda tidak dapat menghapus akun Anda sendiri.';
  end if;

  -- Kembalikan tagihan PENDING menjadi UNPAID dan hapus pembayaran PENDING/REJECTED
  update dev.bills
  set status = 'UNPAID'
  where house_id = target_house.id
    and status = 'PENDING';

  delete from dev.payments
  where status in ('PENDING', 'REJECTED')
    and (
      house_id = target_house.id
      or (target_user_ids is not null and submitted_by = any(target_user_ids))
    );

  -- Jaga keutuhan saldo kas: untuk pembayaran APPROVED yang pernah disubmit akun warga ini,
  -- alihkan referensi submitted_by ke pengurus agar penghapusan akun tidak melanggar FK restrict
  if target_user_ids is not null then
    update dev.payments
    set submitted_by = caller_id,
        notes = case
          when coalesce(notes, '') = '' then '[Eks warga ' || target_house.house_code || ']'
          else notes
        end
    where submitted_by = any(target_user_ids);

    update dev.expenses
    set created_by = caller_id
    where created_by = any(target_user_ids);

    delete from dev.users
    where id = any(target_user_ids);

    foreach uid in array target_user_ids
    loop
      if not exists (select 1 from public.users where id = uid)
         and not exists (select 1 from dev.users where id = uid) then
        delete from auth.users where id = uid;
      end if;
    end loop;
  end if;

  -- Hapus nomor telepon terenkripsi di dev.warga_pii
  if target_warga.id is not null then
    delete from dev.warga_pii where warga_id = target_warga.id;
  end if;

  if coalesce(requested_delete_house, false) then
    -- Mode 2: Hapus permanen warga beserta rumah dari schema dev
    delete from dev.ronda_schedules where house_id = target_house.id;
    delete from dev.bills where house_id = target_house.id;
    delete from dev.house_claim_codes where house_id = target_house.id;
    delete from dev.warga where house_id = target_house.id;
    delete from dev.houses where id = target_house.id;

    return jsonb_build_object(
      'houseCode', target_house.house_code,
      'claimCode', null,
      'message', format('Data warga beserta rumah %s berhasil dihapus permanen.', target_house.house_code)
    );
  else
    -- Mode 1: Hapus data warga & reset akun, pertahankan rumah + buat kode klaim baru
    if target_warga.id is not null then
      update dev.warga
      set head_name = 'Belum diisi',
          ktp_verified = false,
          kk_verified = false,
          ktp_verified_at = null,
          kk_verified_at = null
      where id = target_warga.id;
    else
      insert into dev.warga (house_id, head_name)
      values (target_house.id, 'Belum diisi');
    end if;

    update dev.houses
    set occupancy_status = 'VACANT',
        owner_phone = null,
        is_active = true
    where id = target_house.id;

    new_code := dev.generate_random_claim_code();
    insert into dev.house_claim_codes (house_id, claim_code, failed_attempts, locked_until, updated_at)
    values (target_house.id, new_code, 0, null, now())
    on conflict (house_id) do update set
      claim_code = excluded.claim_code,
      failed_attempts = 0,
      locked_until = null,
      updated_at = now();

    return jsonb_build_object(
      'houseCode', target_house.house_code,
      'claimCode', new_code,
      'message', format('Data warga pada rumah %s berhasil dihapus & direset. Kode klaim baru: %s', target_house.house_code, new_code)
    );
  end if;
end;
$$;

-- =========================================================================
-- 3. RPC public.delete_warga_record (Khusus Schema public)
-- =========================================================================
create or replace function public.delete_warga_record(
  requested_house_id bigint,
  requested_delete_house boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_id uuid := auth.uid();
  target_house record;
  target_warga record;
  target_user_ids uuid[];
  uid uuid;
  new_code text;
  user_exists_in_legacy_dev boolean;
begin
  if caller_id is null then
    raise exception 'Sesi login tidak ditemukan.';
  end if;

  if not (
    public.has_menu_permission('arrears', 'delete')
    or public.current_user_role() in ('SEKRETARIS', 'KETUA', 'ADMIN')
  ) then
    raise exception 'Anda tidak memiliki akses untuk menghapus data warga.';
  end if;

  if requested_house_id is null or requested_house_id <= 0 then
    raise exception 'Pilih data rumah/warga yang valid.';
  end if;

  select id, house_code into target_house
  from public.houses
  where id = requested_house_id
  for update;

  if target_house.id is null then
    raise exception 'Data rumah tidak ditemukan.';
  end if;

  select id, head_name into target_warga
  from public.warga
  where house_id = target_house.id
  for update;

  if target_warga.id is not null then
    select array_agg(id) into target_user_ids
    from public.users
    where warga_id = target_warga.id;
  end if;

  if target_user_ids is not null and caller_id = any(target_user_ids) then
    raise exception 'Anda tidak dapat menghapus akun Anda sendiri.';
  end if;

  -- Kembalikan tagihan PENDING menjadi UNPAID dan hapus pembayaran PENDING/REJECTED
  update public.bills
  set status = 'UNPAID'
  where house_id = target_house.id
    and status = 'PENDING';

  delete from public.payments
  where status in ('PENDING', 'REJECTED')
    and (
      house_id = target_house.id
      or (target_user_ids is not null and submitted_by = any(target_user_ids))
    );

  -- Jaga keutuhan saldo kas: untuk pembayaran APPROVED yang pernah disubmit akun warga ini,
  -- alihkan referensi submitted_by ke pengurus agar penghapusan akun tidak melanggar FK restrict
  if target_user_ids is not null then
    update public.payments
    set submitted_by = caller_id,
        notes = case
          when coalesce(notes, '') = '' then '[Eks warga ' || target_house.house_code || ']'
          else notes
        end
    where submitted_by = any(target_user_ids);

    update public.expenses
    set created_by = caller_id
    where created_by = any(target_user_ids);

    delete from public.users
    where id = any(target_user_ids);

    foreach uid in array target_user_ids
    loop
      if not exists (select 1 from public.users where id = uid) then
        user_exists_in_legacy_dev := false;
        if to_regclass('dev.users') is not null then
          execute 'select exists (select 1 from dev.users where id = $1)'
            into user_exists_in_legacy_dev
            using uid;
        end if;
        if not coalesce(user_exists_in_legacy_dev, false) then
          delete from auth.users where id = uid;
        end if;
      end if;
    end loop;
  end if;

  -- Hapus nomor telepon terenkripsi di public.warga_pii
  if target_warga.id is not null then
    delete from public.warga_pii where warga_id = target_warga.id;
  end if;

  if coalesce(requested_delete_house, false) then
    -- Mode 2: Hapus permanen warga beserta rumah dari schema public
    delete from public.ronda_schedules where house_id = target_house.id;
    delete from public.bills where house_id = target_house.id;
    delete from public.house_claim_codes where house_id = target_house.id;
    delete from public.warga where house_id = target_house.id;
    delete from public.houses where id = target_house.id;

    return jsonb_build_object(
      'houseCode', target_house.house_code,
      'claimCode', null,
      'message', format('Data warga beserta rumah %s berhasil dihapus permanen.', target_house.house_code)
    );
  else
    -- Mode 1: Hapus data warga & reset akun, pertahankan rumah + buat kode klaim baru
    if target_warga.id is not null then
      update public.warga
      set head_name = 'Belum diisi',
          ktp_verified = false,
          kk_verified = false,
          ktp_verified_at = null,
          kk_verified_at = null
      where id = target_warga.id;
    else
      insert into public.warga (house_id, head_name)
      values (target_house.id, 'Belum diisi');
    end if;

    update public.houses
    set occupancy_status = 'VACANT',
        owner_phone = null,
        is_active = true
    where id = target_house.id;

    new_code := public.generate_random_claim_code();
    insert into public.house_claim_codes (house_id, claim_code, failed_attempts, locked_until, updated_at)
    values (target_house.id, new_code, 0, null, now())
    on conflict (house_id) do update set
      claim_code = excluded.claim_code,
      failed_attempts = 0,
      locked_until = null,
      updated_at = now();

    return jsonb_build_object(
      'houseCode', target_house.house_code,
      'claimCode', new_code,
      'message', format('Data warga pada rumah %s berhasil dihapus & direset. Kode klaim baru: %s', target_house.house_code, new_code)
    );
  end if;
end;
$$;

grant execute on function dev.delete_warga_record(bigint, boolean) to authenticated, service_role;
grant execute on function public.delete_warga_record(bigint, boolean) to authenticated, service_role;

notify pgrst, 'reload schema';
notify pgrst, 'reload config';
