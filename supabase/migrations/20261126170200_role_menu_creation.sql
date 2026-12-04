drop function if exists public.create_rbac_role(text, text);

create or replace function public.create_rbac_role(
  requested_role_key text,
  requested_name text,
  requested_menu_ids bigint[]
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_role_key text := upper(trim(requested_role_key));
  normalized_name text := trim(requested_name);
  created_role_id bigint;
begin
  if not public.has_menu_permission('rbac', 'update') then
    raise exception 'Anda tidak memiliki akses untuk membuat role.';
  end if;
  if normalized_role_key is null or normalized_role_key !~ '^[A-Z][A-Z0-9_]{1,29}$' then
    raise exception 'Kode role harus 2 sampai 30 karakter dan hanya berisi huruf kapital, angka, atau garis bawah.';
  end if;
  if normalized_name is null or normalized_name = '' or length(normalized_name) > 80 then
    raise exception 'Nama role wajib diisi dan maksimal 80 karakter.';
  end if;
  if exists (select 1 from public.roles where role_key = normalized_role_key) then
    raise exception 'Kode role sudah digunakan.';
  end if;
  if requested_menu_ids is null or cardinality(requested_menu_ids) = 0 then
    raise exception 'Pilih setidaknya satu menu untuk role.';
  end if;
  if cardinality(requested_menu_ids) <> (
    select count(distinct selected.menu_id)
    from unnest(requested_menu_ids) as selected(menu_id)
  ) then
    raise exception 'Menu yang sama tidak boleh dipilih lebih dari sekali.';
  end if;
  if exists (
    select 1
    from unnest(requested_menu_ids) as selected(menu_id)
    left join public.menus m on m.id = selected.menu_id
    where m.id is null
  ) then
    raise exception 'Salah satu menu yang dipilih tidak ditemukan.';
  end if;
  if normalized_role_key <> 'ADMIN' and exists (
    select 1 from public.menus
    where id = any(requested_menu_ids) and menu_key = 'rbac'
  ) then
    raise exception 'Menu Manajemen RBAC hanya dapat diberikan ke role ADMIN.';
  end if;
  if normalized_role_key <> 'WARGA' and exists (
    select 1 from public.menus
    where id = any(requested_menu_ids) and menu_key = 'bills'
  ) then
    raise exception 'Menu tagihan warga hanya dapat diberikan ke role WARGA.';
  end if;

  insert into public.roles (role_key, name)
  values (normalized_role_key, normalized_name)
  returning id into created_role_id;

  insert into public.role_menus (role_id, menu_id, can_view)
  select created_role_id, m.id, m.id = any(requested_menu_ids)
  from public.menus m;

  return created_role_id;
end;
$$;

grant execute on function public.create_rbac_role(text, text, bigint[]) to authenticated;
revoke all on function public.create_rbac_role(text, text, bigint[]) from public;
