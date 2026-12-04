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
    'residentType', u.resident_type,
    'houseCode', h.house_code,
    'blockCode', h.block_code,
    'houseNumber', h.house_number,
    'headName', case when u.resident_type = 'TENANT' then u.full_name else w.head_name end,
    'occupancyStatus', case when u.resident_type = 'TENANT' then 'RENTED' else h.occupancy_status end,
    'ownerPhone', case when u.resident_type = 'TENANT' then null else h.owner_phone end,
    'ktpVerified', case when u.resident_type = 'TENANT' then false else coalesce(w.ktp_verified, false) end,
    'kkVerified', case when u.resident_type = 'TENANT' then false else coalesce(w.kk_verified, false) end,
    'phone', case
      when u.resident_type = 'TENANT' then null
      when r.role_key in ('SEKRETARIS', 'ADMIN') then app_private.decrypt_phone_schema('public', w.id)
      else null
    end,
    'phoneMasked', case when u.resident_type = 'TENANT' then null else pii.phone_masked end,
    'createdAt', u.created_at
  )
  into result_payload
  from public.users u
  left join public.roles r on r.id = u.role_id
  left join public.warga w on w.id = u.warga_id
  join public.houses h on h.id = coalesce(u.house_id, w.house_id)
  left join public.warga_pii pii on pii.warga_id = w.id
  where u.id = auth.uid()
    and u.is_active
    and u.resident_type in ('OWNER', 'TENANT');

  if result_payload is null then
    raise exception 'Data profil rumah warga tidak ditemukan.';
  end if;

  return result_payload;
end;
$$;
