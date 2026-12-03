-- Local-only profile seed. Create the Auth user in local Supabase first.
do $seed_local_admin$
declare
  admin_auth_id uuid;
  admin_role_id bigint;
begin
  select au.id
  into admin_auth_id
  from auth.users au
  where lower(au.email) = 'admin@auth.kaskita.invalid';

  if admin_auth_id is null then
    raise exception 'Auth user admin@auth.kaskita.invalid is missing. Create it in local Supabase Studio first.';
  end if;

  perform public.normalize_auth_user_tokens(admin_auth_id);

  select r.id
  into admin_role_id
  from public.roles r
  where r.role_key = 'ADMIN';

  if admin_role_id is null then
    raise exception 'Role ADMIN is missing. Apply local migrations and seed.sql first.';
  end if;

  if exists (
    select 1
    from public.users u
    where u.username_lower = 'admin'
      and u.id <> admin_auth_id
  ) then
    raise exception 'Username admin is already assigned to another profile.';
  end if;

  if exists (
    select 1
    from public.users u
    where u.id = admin_auth_id
      and (
        u.username_lower <> 'admin'
        or u.role_id <> admin_role_id
        or not u.is_active
      )
  ) then
    raise exception 'The Auth user already has a conflicting or inactive public.users profile.';
  end if;

  insert into public.users (id, username, full_name, role_id, is_active)
  select admin_auth_id, 'admin', 'Administrator Lokal', admin_role_id, true
  where not exists (
    select 1 from public.users u where u.id = admin_auth_id
  );
end
$seed_local_admin$;
