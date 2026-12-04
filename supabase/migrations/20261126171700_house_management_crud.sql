create or replace view public.v_house_arrears with (security_invoker = true) as
select h.id as house_id,
       h.house_code,
       w.head_name,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount,
       h.block_code,
       h.house_number,
       h.is_active
from public.houses h
join public.warga w on w.house_id = h.id
left join public.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active, w.head_name;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, true, true, true, true
from public.roles r
cross join public.menus m
where r.role_key = 'KETUA'
  and m.menu_key = 'arrears'
on conflict (role_id, menu_id) do update set
  can_view = excluded.can_view,
  can_create = excluded.can_create,
  can_update = excluded.can_update,
  can_delete = excluded.can_delete;

create or replace function public.save_house_record(
  requested_house_id bigint,
  requested_block_code text,
  requested_house_number text,
  requested_head_name text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_block_code text := upper(trim(coalesce(requested_block_code, '')));
  normalized_house_number text := upper(trim(coalesce(requested_house_number, '')));
  normalized_head_name text := trim(coalesce(requested_head_name, ''));
  normalized_house_code text;
  saved_house_id bigint;
begin
  if requested_house_id is null then
    if not public.has_menu_permission('arrears', 'create') then
      raise exception 'Anda tidak memiliki akses untuk menambahkan rumah.';
    end if;
  elsif not public.has_menu_permission('arrears', 'update') then
    raise exception 'Anda tidak memiliki akses untuk mengubah data rumah.';
  end if;

  if normalized_block_code !~ '^[A-Z0-9]{1,10}$' then
    raise exception 'Kode blok hanya boleh berisi 1 sampai 10 huruf atau angka.';
  end if;
  if normalized_house_number !~ '^[A-Z0-9][A-Z0-9/-]{0,19}$' then
    raise exception 'Nomor rumah tidak valid.';
  end if;
  if normalized_head_name = '' or length(normalized_head_name) > 120 then
    raise exception 'Nama kepala warga wajib diisi dan maksimal 120 karakter.';
  end if;

  normalized_house_code := normalized_block_code || '-' || normalized_house_number;

  if requested_house_id is null then
    insert into public.houses (block_code, house_number, house_code)
    values (normalized_block_code, normalized_house_number, normalized_house_code)
    returning id into saved_house_id;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name);
  else
    update public.houses
    set block_code = normalized_block_code,
        house_number = normalized_house_number,
        house_code = normalized_house_code
    where id = requested_house_id
    returning id into saved_house_id;

    if saved_house_id is null then
      raise exception 'Data rumah tidak ditemukan.';
    end if;

    insert into public.warga (house_id, head_name)
    values (saved_house_id, normalized_head_name)
    on conflict (house_id) do update set head_name = excluded.head_name;
  end if;

  return saved_house_id;
end;
$$;

create or replace function public.set_house_active(
  requested_house_id bigint,
  requested_is_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if requested_house_id is null or requested_is_active is null then
    raise exception 'Data status rumah tidak valid.';
  end if;
  if requested_is_active then
    if not public.has_menu_permission('arrears', 'update') then
      raise exception 'Anda tidak memiliki akses untuk mengaktifkan rumah.';
    end if;
  elsif not public.has_menu_permission('arrears', 'delete') then
    raise exception 'Anda tidak memiliki akses untuk menonaktifkan rumah.';
  end if;

  update public.houses
  set is_active = requested_is_active
  where id = requested_house_id;
  if not found then
    raise exception 'Data rumah tidak ditemukan.';
  end if;
end;
$$;

grant execute on function public.save_house_record(bigint, text, text, text) to authenticated;
grant execute on function public.set_house_active(bigint, boolean) to authenticated;
revoke all on function public.save_house_record(bigint, text, text, text) from public;
revoke all on function public.set_house_active(bigint, boolean) from public;
