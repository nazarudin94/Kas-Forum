do $$
begin
  if exists (
    select warga_id
    from public.users
    where warga_id is not null
    group by warga_id
    having count(*) > 1
  ) then
    raise exception 'Setiap data warga hanya boleh terhubung ke satu akun sebelum migration user management diterapkan.';
  end if;
end;
$$;

create unique index if not exists users_warga_id_unique
on public.users (warga_id)
where warga_id is not null;

create or replace function public.create_rbac_role(
  requested_role_key text,
  requested_name text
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

  insert into public.roles (role_key, name)
  values (normalized_role_key, normalized_name)
  returning id into created_role_id;

  insert into public.role_menus (role_id, menu_id)
  select created_role_id, id
  from public.menus;

  return created_role_id;
end;
$$;

create or replace function public.set_user_active(
  requested_user_id uuid,
  requested_is_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_role_key text;
  current_is_active boolean;
  active_admin_count integer;
begin
  if requested_is_active is null then
    raise exception 'Status akun tidak valid.';
  end if;
  if not public.has_menu_permission('rbac', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah status pengguna.';
  end if;
  if requested_user_id = (select auth.uid()) and not requested_is_active then
    raise exception 'Anda tidak dapat menonaktifkan akun sendiri.';
  end if;

  select r.role_key, u.is_active
  into target_role_key, current_is_active
  from public.users u
  join public.roles r on r.id = u.role_id
  where u.id = requested_user_id
  for update of u;
  if target_role_key is null then
    raise exception 'Profil pengguna tidak ditemukan.';
  end if;

  if target_role_key = 'ADMIN' and current_is_active and not requested_is_active then
    perform 1
    from public.roles
    where role_key = 'ADMIN'
    for update;

    select count(*) into active_admin_count
    from public.users u
    join public.roles r on r.id = u.role_id
    where u.is_active and r.role_key = 'ADMIN';
    if active_admin_count <= 1 then
      raise exception 'Tidak dapat menonaktifkan ADMIN terakhir yang aktif.';
    end if;
  end if;

  update public.users
  set is_active = requested_is_active,
      updated_at = now()
  where id = requested_user_id;
end;
$$;

grant execute on function public.set_user_active(uuid, boolean) to authenticated;
revoke all on function public.set_user_active(uuid, boolean) from public;
grant execute on function public.create_rbac_role(text, text) to authenticated;
revoke all on function public.create_rbac_role(text, text) from public;
