insert into public.menus (menu_key, label, path, sort_order)
values ('pengurus', 'Pengurus', '/dashboard/warga/pengurus', 36)
on conflict (menu_key) do update
set label = excluded.label,
    path = excluded.path,
    sort_order = excluded.sort_order;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, true, false, false, false
from public.roles r
cross join public.menus m
where r.role_key = 'WARGA'
  and m.menu_key = 'pengurus'
on conflict (role_id, menu_id) do update
set can_view = excluded.can_view,
    can_create = excluded.can_create,
    can_update = excluded.can_update,
    can_delete = excluded.can_delete;

do $$
begin
  if to_regclass('dev.menus') is not null
    and to_regclass('dev.roles') is not null
    and to_regclass('dev.role_menus') is not null then
    execute $menu$
      insert into dev.menus (menu_key, label, path, sort_order)
      values ('pengurus', 'Pengurus', '/dashboard/warga/pengurus', 36)
      on conflict (menu_key) do update
      set label = excluded.label,
          path = excluded.path,
          sort_order = excluded.sort_order
    $menu$;

    execute $permissions$
      insert into dev.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
      select r.id, m.id, true, false, false, false
      from dev.roles r
      cross join dev.menus m
      where r.role_key = 'WARGA'
        and m.menu_key = 'pengurus'
      on conflict (role_id, menu_id) do nothing
    $permissions$;
  end if;
end;
$$;

notify pgrst, 'reload schema';
