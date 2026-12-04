create or replace function app_private.get_warga_phone_masked(target_warga_id bigint)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
begin
  if caller_user_id is null or not exists (
    select 1
    from public.users u
    where u.id = caller_user_id
      and u.is_active
  ) then
    return null;
  end if;

  return (
    select p.phone_masked
    from public.warga_pii p
    where p.warga_id = target_warga_id
  );
end;
$$;

create or replace function app_private.get_warga_phone_for_manager(target_warga_id bigint)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
  caller_warga_id bigint;
  caller_role text;
begin
  if caller_user_id is null then
    return null;
  end if;

  select u.warga_id, r.role_key
  into caller_warga_id, caller_role
  from public.users u
  join public.roles r on r.id = u.role_id
  where u.id = caller_user_id
    and u.is_active;

  if caller_role is null then
    return null;
  end if;

  if caller_warga_id = target_warga_id
    or caller_role in ('SEKRETARIS', 'ADMIN') then
    return app_private.decrypt_phone(target_warga_id);
  end if;

  return null;
end;
$$;

create or replace function app_private.get_warga_phone_masked_schema(
  target_schema text,
  target_warga_id bigint
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
  caller_is_active boolean;
  masked text;
begin
  if target_schema not in ('public', 'dev') then
    raise exception 'Schema tidak valid.';
  end if;
  if caller_user_id is null then
    return null;
  end if;

  execute format(
    'select is_active from %I.users where id = $1',
    target_schema
  )
  into caller_is_active
  using caller_user_id;

  if not coalesce(caller_is_active, false) then
    return null;
  end if;

  execute format(
    'select phone_masked from %I.warga_pii where warga_id = $1',
    target_schema
  )
  into masked
  using target_warga_id;

  return masked;
end;
$$;

create or replace function app_private.get_warga_phone_for_manager_schema(
  target_schema text,
  target_warga_id bigint
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
  caller_warga_id bigint;
  caller_is_active boolean;
  caller_role text;
begin
  if target_schema not in ('public', 'dev') then
    raise exception 'Schema tidak valid.';
  end if;
  if caller_user_id is null then
    return null;
  end if;

  execute format(
    'select u.warga_id, u.is_active, r.role_key
     from %I.users u
     join %I.roles r on r.id = u.role_id
     where u.id = $1',
    target_schema,
    target_schema
  )
  into caller_warga_id, caller_is_active, caller_role
  using caller_user_id;

  if not coalesce(caller_is_active, false) or caller_role is null then
    return null;
  end if;

  if caller_warga_id = target_warga_id
    or caller_role in ('SEKRETARIS', 'ADMIN') then
    return app_private.decrypt_phone_schema(target_schema, target_warga_id);
  end if;

  return null;
end;
$$;

revoke all on function app_private.get_warga_phone_masked(bigint) from public, anon;
revoke all on function app_private.get_warga_phone_for_manager(bigint) from public, anon;
revoke all on function app_private.get_warga_phone_masked_schema(text, bigint) from public, anon;
revoke all on function app_private.get_warga_phone_for_manager_schema(text, bigint) from public, anon;

grant execute on function app_private.get_warga_phone_masked(bigint) to authenticated;
grant execute on function app_private.get_warga_phone_for_manager(bigint) to authenticated;
grant execute on function app_private.get_warga_phone_masked_schema(text, bigint) to authenticated;
grant execute on function app_private.get_warga_phone_for_manager_schema(text, bigint) to authenticated;
