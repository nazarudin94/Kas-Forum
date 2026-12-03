do $$
declare
  target_schema text;
begin
  for target_schema in
    select schema_name
    from (values ('public'), ('dev')) schemas(schema_name)
    where to_regclass(format('%I.roles', schema_name)) is not null
      and to_regclass(format('%I.menus', schema_name)) is not null
      and to_regclass(format('%I.role_menus', schema_name)) is not null
  loop
    execute format(
      'insert into %I.menus (menu_key, label, path, sort_order) values (''user_password_reset'', ''Reset Password Warga'', ''#password-reset'', 110) on conflict (menu_key) do update set label = excluded.label, path = excluded.path, sort_order = excluded.sort_order',
      target_schema
    );
    execute format($permissions$
      insert into %I.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
      select r.id,
             m.id,
             r.role_key = 'SEKRETARIS',
             r.role_key = 'SEKRETARIS',
             false,
             false
      from %I.roles r
      cross join %I.menus m
      where m.menu_key = 'user_password_reset'
      on conflict (role_id, menu_id) do nothing
    $permissions$, target_schema, target_schema, target_schema);
    execute format(
      'update %I.role_menus rm set can_view = true, can_create = true from %I.roles r, %I.menus m where rm.role_id = r.id and rm.menu_id = m.id and r.role_key = ''SEKRETARIS'' and m.menu_key = ''user_password_reset''',
      target_schema,
      target_schema,
      target_schema
    );

    if to_regprocedure(format('%I.admin_reset_warga_password(uuid,text)', target_schema)) is not null then
      execute format(
        'revoke all on function %I.admin_reset_warga_password(uuid, text) from public, anon, authenticated, service_role',
        target_schema
      );
    end if;
  end loop;
end $$;

notify pgrst, 'reload schema';
