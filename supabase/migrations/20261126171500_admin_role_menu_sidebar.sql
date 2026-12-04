insert into public.menus (menu_key, label, path, sort_order)
values ('role_menu', 'Role Menu', '/dashboard/admin/role-menu', 100)
on conflict (menu_key) do update
set label = excluded.label, path = excluded.path, sort_order = excluded.sort_order;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, true, true, true, false
from public.roles r
cross join public.menus m
where r.role_key = 'ADMIN'
  and m.menu_key in ('rbac', 'role_menu')
on conflict (role_id, menu_id) do update set
  can_view = excluded.can_view,
  can_create = excluded.can_create,
  can_update = excluded.can_update,
  can_delete = excluded.can_delete;

drop policy if exists "menus visible to own role or rbac managers" on public.menus;
create policy "menus visible to own role or role menu managers"
on public.menus for select to authenticated
using (
  public.has_menu_permission('rbac', 'view')
  or public.has_menu_permission('role_menu', 'view')
  or exists (
    select 1
    from public.users u
    join public.role_menus rm on rm.role_id = u.role_id
    where u.id = (select auth.uid())
      and u.is_active
      and rm.menu_id = menus.id
      and rm.can_view
  )
);

drop policy if exists "role menu assignments visible to own role or rbac managers" on public.role_menus;
create policy "role menu assignments visible to own role or role menu managers"
on public.role_menus for select to authenticated
using (
  role_id = (select role_id from public.users where id = (select auth.uid()) and is_active)
  or public.has_menu_permission('rbac', 'view')
  or public.has_menu_permission('role_menu', 'view')
);

create or replace function public.save_role_menu_matrix(
  requested_role_id bigint,
  requested_permissions jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_role_key text;
  rbac_menu_id bigint;
  role_menu_id bigint;
  permission_count integer;
begin
  if not public.has_menu_permission('role_menu', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah permission Role Menu.';
  end if;
  if jsonb_typeof(requested_permissions) <> 'array' then
    raise exception 'Format permission RBAC tidak valid.';
  end if;

  select role_key into target_role_key
  from public.roles
  where id = requested_role_id;
  if target_role_key is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  select id into rbac_menu_id from public.menus where menu_key = 'rbac';
  select id into role_menu_id from public.menus where menu_key = 'role_menu';
  select count(*) into permission_count
  from jsonb_to_recordset(requested_permissions) as p(
    menu_id bigint,
    can_view boolean,
    can_create boolean,
    can_update boolean,
    can_delete boolean
  )
  where p.menu_id is not null;

  if permission_count <> (select count(*) from public.menus) then
    raise exception 'Permission harus dikirim untuk semua menu.';
  end if;
  if exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    where p.menu_id is null
      or p.can_view is null
      or p.can_create is null
      or p.can_update is null
      or p.can_delete is null
      or (not p.can_view and (p.can_create or p.can_update or p.can_delete))
  ) then
    raise exception 'Kombinasi permission RBAC tidak valid.';
  end if;
  if target_role_key = 'ADMIN' and (
    not exists (
      select 1
      from jsonb_to_recordset(requested_permissions) as p(
        menu_id bigint,
        can_view boolean,
        can_create boolean,
        can_update boolean,
        can_delete boolean
      )
      where p.menu_id = rbac_menu_id and p.can_view and p.can_update
    )
    or not exists (
      select 1
      from jsonb_to_recordset(requested_permissions) as p(
        menu_id bigint,
        can_view boolean,
        can_create boolean,
        can_update boolean,
        can_delete boolean
      )
      where p.menu_id = role_menu_id and p.can_view and p.can_update
    )
  ) then
    raise exception 'Role ADMIN harus tetap memiliki akses melihat dan mengubah Manajemen RBAC dan Role Menu.';
  end if;
  if target_role_key = 'ADMIN' and exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    join public.menus m on m.id = p.menu_id
    where m.menu_key not in ('rbac', 'role_menu')
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Role ADMIN hanya dapat memiliki akses ke menu Manajemen RBAC dan Role Menu.';
  end if;
  if target_role_key <> 'ADMIN' and exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    join public.menus m on m.id = p.menu_id
    where m.menu_key in ('rbac', 'role_menu')
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Menu Manajemen RBAC dan Role Menu hanya dapat diberikan ke role ADMIN.';
  end if;
  if target_role_key <> 'WARGA' and exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    join public.menus m on m.id = p.menu_id
    where m.menu_key = 'bills'
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Menu tagihan warga hanya dapat diberikan ke role WARGA.';
  end if;

  delete from public.role_menus where role_id = requested_role_id;
  insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
  select requested_role_id, p.menu_id, p.can_view, p.can_create, p.can_update, p.can_delete
  from jsonb_to_recordset(requested_permissions) as p(
    menu_id bigint,
    can_view boolean,
    can_create boolean,
    can_update boolean,
    can_delete boolean
  );
end;
$$;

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
  if not public.has_menu_permission('role_menu', 'update') then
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
    where id = any(requested_menu_ids) and menu_key in ('rbac', 'role_menu')
  ) then
    raise exception 'Menu Manajemen RBAC dan Role Menu hanya dapat diberikan ke role ADMIN.';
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
