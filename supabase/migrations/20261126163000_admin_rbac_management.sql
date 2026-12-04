alter table public.roles drop constraint if exists roles_role_key_check;
alter table public.roles
  add constraint roles_role_key_check
  check (role_key ~ '^[A-Z][A-Z0-9_]{1,29}$');

insert into public.roles (role_key, name)
values ('ADMIN', 'Administrator')
on conflict (role_key) do update set name = excluded.name;

insert into public.menus (menu_key, label, path, sort_order)
values ('rbac', 'Manajemen RBAC', '/dashboard/admin/rbac', 90)
on conflict (menu_key) do update
set label = excluded.label, path = excluded.path, sort_order = excluded.sort_order;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id,
       m.menu_key = 'rbac',
       m.menu_key = 'rbac',
       m.menu_key = 'rbac',
       false
from public.roles r
cross join public.menus m
where r.role_key = 'ADMIN'
on conflict (role_id, menu_id) do update set
  can_view = excluded.can_view,
  can_create = excluded.can_create,
  can_update = excluded.can_update,
  can_delete = excluded.can_delete;

drop policy if exists "users read own profile or assigned staff profile list" on public.users;
create policy "users read own profile or authorized account lists"
on public.users for select to authenticated
using (
  id = (select auth.uid())
  or public.has_menu_permission('income', 'view')
  or public.has_menu_permission('review', 'view')
  or public.has_menu_permission('rbac', 'view')
);

drop policy if exists "menus visible when assigned to own role" on public.menus;
create policy "menus visible to own role or rbac managers"
on public.menus for select to authenticated
using (
  public.has_menu_permission('rbac', 'view')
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

drop policy if exists "role menu assignments visible to own role" on public.role_menus;
create policy "role menu assignments visible to own role or rbac managers"
on public.role_menus for select to authenticated
using (
  role_id = (select role_id from public.users where id = (select auth.uid()) and is_active)
  or public.has_menu_permission('rbac', 'view')
);

drop policy if exists "houses readable by assigned roles or own household" on public.houses;
create policy "houses readable by assigned roles or own household"
on public.houses for select to authenticated
using (
  public.has_menu_permission('funds', 'view')
  or public.has_menu_permission('arrears', 'view')
  or public.has_menu_permission('rbac', 'view')
  or id = public.current_warga_house_id()
);

drop policy if exists "warga readable by assigned roles or own profile" on public.warga;
create policy "warga readable by assigned roles or own profile"
on public.warga for select to authenticated
using (
  public.has_menu_permission('funds', 'view')
  or public.has_menu_permission('arrears', 'view')
  or public.has_menu_permission('rbac', 'view')
  or id = (select warga_id from public.users where id = (select auth.uid()) and is_active)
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
  permission_count integer;
begin
  if not public.has_menu_permission('rbac', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah permission RBAC.';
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
  if target_role_key = 'ADMIN' and not exists (
    select 1
    from jsonb_to_recordset(requested_permissions) as p(
      menu_id bigint,
      can_view boolean,
      can_create boolean,
      can_update boolean,
      can_delete boolean
    )
    where p.menu_id = rbac_menu_id and p.can_view and p.can_update
  ) then
    raise exception 'Role ADMIN harus tetap memiliki akses melihat dan mengubah RBAC.';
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
    where m.menu_key <> 'rbac'
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Role ADMIN hanya dapat memiliki akses ke menu Manajemen RBAC.';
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
    where m.menu_key = 'rbac'
      and (p.can_view or p.can_create or p.can_update or p.can_delete)
  ) then
    raise exception 'Menu Manajemen RBAC hanya dapat diberikan ke role ADMIN.';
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

create or replace function public.assign_user_role(
  requested_user_id uuid,
  requested_role_id bigint,
  requested_warga_id bigint default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_role_key text;
  current_role_key text;
  current_user_active boolean;
  active_admin_count integer;
begin
  if not public.has_menu_permission('rbac', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah role pengguna.';
  end if;

  select role_key into target_role_key
  from public.roles
  where id = requested_role_id;
  if target_role_key is null then
    raise exception 'Role tidak ditemukan.';
  end if;

  select r.role_key, u.is_active into current_role_key, current_user_active
  from public.users u
  join public.roles r on r.id = u.role_id
  where u.id = requested_user_id
  for update of u;
  if current_role_key is null then
    raise exception 'Profil pengguna tidak ditemukan.';
  end if;

  if target_role_key = 'WARGA' then
    if requested_warga_id is null
      or not exists (select 1 from public.warga where id = requested_warga_id) then
      raise exception 'Pilih data warga untuk role WARGA.';
    end if;
    perform 1
    from public.warga
    where id = requested_warga_id
    for update;
    if exists (
      select 1 from public.users
      where warga_id = requested_warga_id and id <> requested_user_id
    ) then
      raise exception 'Data warga tersebut sudah terhubung ke akun lain.';
    end if;
  elsif requested_warga_id is not null then
    raise exception 'Role pengurus tidak boleh memiliki data warga.';
  end if;

  if current_role_key = 'ADMIN' and current_user_active and target_role_key <> 'ADMIN' then
    perform 1
    from public.roles
    where role_key = 'ADMIN'
    for update;

    select count(*) into active_admin_count
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.is_active and r.role_key = 'ADMIN';
    if active_admin_count <= 1 then
      raise exception 'Tidak dapat menghapus role ADMIN terakhir yang aktif.';
    end if;
  end if;

  update public.users
  set role_id = requested_role_id,
      warga_id = requested_warga_id,
      updated_at = now()
  where id = requested_user_id;
end;
$$;

grant execute on function public.save_role_menu_matrix(bigint, jsonb) to authenticated;
grant execute on function public.assign_user_role(uuid, bigint, bigint) to authenticated;
revoke all on function public.save_role_menu_matrix(bigint, jsonb) from public;
revoke all on function public.assign_user_role(uuid, bigint, bigint) from public;
