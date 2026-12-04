alter table public.resident_documents
  add column if not exists submission_method text;

update public.resident_documents
set submission_method = 'DIGITAL'
where submission_method is null;

alter table public.resident_documents
  alter column submission_method set default 'DIGITAL',
  alter column submission_method set not null,
  alter column object_path drop not null;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.resident_documents'::regclass
      and conname = 'resident_documents_submission_method_check'
  ) then
    alter table public.resident_documents
      add constraint resident_documents_submission_method_check
      check (submission_method in ('DIGITAL', 'PHYSICAL'));
  end if;
end $$;

insert into public.resident_documents (
  user_id,
  house_id,
  resident_type,
  resident_name,
  document_type,
  object_path,
  submission_method,
  status,
  uploaded_at,
  reviewed_at
)
select
  u.id,
  w.house_id,
  'OWNER',
  u.full_name,
  legacy.document_type,
  null,
  'PHYSICAL',
  'VERIFIED',
  coalesce(legacy.verified_at, now()),
  coalesce(legacy.verified_at, now())
from public.users u
join public.warga w on w.id = u.warga_id
cross join lateral (
  values
    ('KTP'::text, w.ktp_verified, w.ktp_verified_at),
    ('KK'::text, w.kk_verified, w.kk_verified_at)
) as legacy(document_type, is_verified, verified_at)
where u.resident_type = 'OWNER'
  and legacy.is_verified
  and not exists (
    select 1
    from public.resident_documents existing
    where existing.user_id = u.id
      and existing.document_type = legacy.document_type
  )
on conflict (user_id, document_type) do nothing;

create or replace function public.save_resident_document(
  requested_document_type text,
  requested_object_path text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_id uuid := auth.uid();
  caller_user record;
  expected_path text;
  previous_path text;
  has_legacy_physical boolean;
begin
  if caller_id is null then
    raise exception 'Sesi login tidak valid.';
  end if;
  if requested_document_type is null or requested_document_type not in ('KTP', 'KK') then
    raise exception 'Jenis dokumen tidak valid.';
  end if;

  select u.warga_id,
         u.house_id,
         u.resident_type,
         u.full_name,
         u.is_active,
         coalesce(u.house_id, w.house_id) as resolved_house_id,
         coalesce(w.ktp_verified, false) as ktp_verified,
         coalesce(w.kk_verified, false) as kk_verified
  into caller_user
  from public.users u
  left join public.warga w on w.id = u.warga_id
  where u.id = caller_id
  for update of u;

  if not found then
    raise exception 'Akun warga aktif tidak ditemukan.';
  end if;
  if not caller_user.is_active or caller_user.resident_type not in ('OWNER', 'TENANT') then
    raise exception 'Akun warga aktif tidak ditemukan.';
  end if;
  if caller_user.resolved_house_id is null then
    raise exception 'Akun belum terhubung ke rumah.';
  end if;

  expected_path := 'public/' || caller_id::text || '/' || requested_document_type || '.webp';
  if requested_object_path is null or requested_object_path <> expected_path then
    raise exception 'Lokasi penyimpanan tidak valid.';
  end if;

  if exists (
    select 1
    from public.resident_documents d
    where d.user_id = caller_id
      and d.document_type = requested_document_type
      and d.submission_method = 'PHYSICAL'
  ) then
    raise exception 'Berkas ini sudah dicatat diserahkan secara fisik; unggahan digital tidak diperlukan.';
  end if;

  has_legacy_physical := case
    when requested_document_type = 'KTP' then caller_user.ktp_verified
    else caller_user.kk_verified
  end;
  if caller_user.resident_type = 'OWNER'
    and has_legacy_physical
    and not exists (
      select 1
      from public.resident_documents d
      where d.user_id = caller_id
        and d.document_type = requested_document_type
        and d.submission_method = 'DIGITAL'
    )
  then
    raise exception 'Berkas ini sudah diverifikasi secara fisik; unggahan digital tidak diperlukan.';
  end if;

  select d.object_path into previous_path
  from public.resident_documents d
  where d.user_id = caller_id
    and d.document_type = requested_document_type
    and d.submission_method = 'DIGITAL';

  insert into public.resident_documents (
    user_id,
    house_id,
    resident_type,
    resident_name,
    document_type,
    object_path,
    submission_method,
    status,
    review_note,
    uploaded_at,
    reviewed_at,
    reviewed_by,
    retention_until
  )
  values (
    caller_id,
    caller_user.resolved_house_id,
    caller_user.resident_type,
    caller_user.full_name,
    requested_document_type,
    requested_object_path,
    'DIGITAL',
    'PENDING',
    null,
    now(),
    null,
    null,
    null
  )
  on conflict (user_id, document_type) do update
  set house_id = excluded.house_id,
      resident_type = excluded.resident_type,
      resident_name = excluded.resident_name,
      object_path = excluded.object_path,
      submission_method = 'DIGITAL',
      status = 'PENDING',
      review_note = null,
      uploaded_at = now(),
      reviewed_at = null,
      reviewed_by = null,
      retention_until = null;

  if caller_user.resident_type = 'OWNER' and caller_user.warga_id is not null then
    if requested_document_type = 'KTP' then
      update public.warga
      set ktp_verified = false, ktp_verified_at = null
      where id = caller_user.warga_id;
    else
      update public.warga
      set kk_verified = false, kk_verified_at = null
      where id = caller_user.warga_id;
    end if;
  end if;

  return previous_path;
end;
$$;

create or replace function public.submit_resident_document_physical(
  requested_document_type text,
  requested_user_id uuid,
  requested_warga_id bigint,
  requested_house_id bigint,
  requested_received boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_user record;
begin
  if auth.uid() is null
    or public.current_user_role() not in ('SEKRETARIS', 'KETUA', 'ADMIN')
    or not public.has_menu_permission('arrears', 'update')
  then
    raise exception 'Anda tidak memiliki izin mencatat penyerahan berkas fisik.';
  end if;
  if requested_document_type is null or requested_document_type not in ('KTP', 'KK') then
    raise exception 'Jenis dokumen tidak valid.';
  end if;
  if requested_received is null or requested_house_id is null then
    raise exception 'Status penerimaan dan rumah wajib diisi.';
  end if;

  if requested_user_id is not null then
    select u.id,
           u.warga_id,
           coalesce(u.house_id, w.house_id) as resolved_house_id,
           u.resident_type,
           u.full_name,
           u.is_active
    into target_user
    from public.users u
    left join public.warga w on w.id = u.warga_id
    where u.id = requested_user_id
    for update of u;

    if not found then
      raise exception 'Akun warga tidak ditemukan pada rumah tersebut.';
    end if;
    if not target_user.is_active
      or target_user.resident_type not in ('OWNER', 'TENANT')
      or target_user.resolved_house_id <> requested_house_id
      or (requested_warga_id is not null and target_user.warga_id is distinct from requested_warga_id)
    then
      raise exception 'Akun warga tidak ditemukan pada rumah tersebut.';
    end if;

    if exists (
      select 1
      from public.resident_documents d
      where d.user_id = requested_user_id
        and d.document_type = requested_document_type
        and d.submission_method = 'DIGITAL'
    ) then
      raise exception 'Berkas ini sudah dikirim secara digital; penyerahan fisik tidak diperlukan.';
    end if;

    if requested_received then
      insert into public.resident_documents (
        user_id,
        house_id,
        resident_type,
        resident_name,
        document_type,
        object_path,
        submission_method,
        status,
        review_note,
        uploaded_at,
        reviewed_at,
        reviewed_by,
        retention_until
      )
      values (
        target_user.id,
        target_user.resolved_house_id,
        target_user.resident_type,
        target_user.full_name,
        requested_document_type,
        null,
        'PHYSICAL',
        'VERIFIED',
        null,
        now(),
        now(),
        auth.uid(),
        null
      )
      on conflict (user_id, document_type) do update
      set house_id = excluded.house_id,
          resident_type = excluded.resident_type,
          resident_name = excluded.resident_name,
          object_path = null,
          submission_method = 'PHYSICAL',
          status = 'VERIFIED',
          review_note = null,
          uploaded_at = now(),
          reviewed_at = now(),
          reviewed_by = auth.uid(),
          retention_until = null;
    else
      delete from public.resident_documents d
      where d.user_id = requested_user_id
        and d.document_type = requested_document_type
        and d.submission_method = 'PHYSICAL';
    end if;

    if target_user.resident_type = 'OWNER' and target_user.warga_id is not null then
      if requested_document_type = 'KTP' then
        update public.warga
        set ktp_verified = requested_received,
            ktp_verified_at = case when requested_received then now() else null end
        where id = target_user.warga_id;
      else
        update public.warga
        set kk_verified = requested_received,
            kk_verified_at = case when requested_received then now() else null end
        where id = target_user.warga_id;
      end if;
    end if;
  else
    if requested_warga_id is null then
      raise exception 'ID akun atau data warga wajib diisi.';
    end if;

    perform 1
    from public.warga w
    where w.id = requested_warga_id
      and w.house_id = requested_house_id
      and not exists (
        select 1
        from public.users u
        where u.resident_type = 'OWNER'
          and u.warga_id = w.id
          and u.is_active
      )
    for update;

    if not found then
      raise exception 'Data pemilik tanpa akun tidak ditemukan pada rumah tersebut.';
    end if;

    if requested_document_type = 'KTP' then
      update public.warga
      set ktp_verified = requested_received,
          ktp_verified_at = case when requested_received then now() else null end
      where id = requested_warga_id;
    else
      update public.warga
      set kk_verified = requested_received,
          kk_verified_at = case when requested_received then now() else null end
      where id = requested_warga_id;
    end if;
  end if;
end;
$$;

create or replace function public.get_house_resident_document_status(requested_house_id bigint)
returns table (
  id bigint,
  user_id uuid,
  warga_id bigint,
  house_id bigint,
  resident_type text,
  resident_name text,
  document_type text,
  submission_method text,
  status text,
  review_note text,
  object_path text,
  uploaded_at timestamptz,
  reviewed_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null
    or public.current_user_role() not in ('SEKRETARIS', 'KETUA', 'ADMIN')
    or not public.has_menu_permission('arrears', 'view')
  then
    raise exception 'Anda tidak memiliki izin melihat berkas warga.';
  end if;

  return query
  with resident_accounts as (
    select
      u.id as account_id,
      u.warga_id as linked_warga_id,
      coalesce(u.house_id, w.house_id) as resident_house_id,
      u.resident_type as account_resident_type,
      u.full_name as account_full_name
    from public.users u
    left join public.warga w on w.id = u.warga_id
    where u.is_active
      and u.resident_type in ('OWNER', 'TENANT')
      and coalesce(u.house_id, w.house_id) = requested_house_id

    union all

    select
      null::uuid,
      w.id,
      w.house_id,
      'OWNER'::text,
      w.head_name
    from public.warga w
    where w.house_id = requested_house_id
      and not exists (
        select 1
        from public.users owner_account
        where owner_account.is_active
          and owner_account.resident_type = 'OWNER'
          and owner_account.warga_id = w.id
      )
  ),
  document_types as (
    select unnest(array['KTP'::text, 'KK'::text]) as document_type
  )
  select
    d.id,
    r.account_id,
    r.linked_warga_id,
    r.resident_house_id,
    r.account_resident_type,
    r.account_full_name,
    dt.document_type,
    coalesce(
      d.submission_method,
      case
        when r.account_resident_type = 'OWNER'
          and case when dt.document_type = 'KTP' then w.ktp_verified else w.kk_verified end
        then 'PHYSICAL'
        else null
      end
    ),
    coalesce(
      d.status,
      case
        when r.account_resident_type = 'OWNER'
          and case when dt.document_type = 'KTP' then w.ktp_verified else w.kk_verified end
        then 'VERIFIED'
        else null
      end
    ),
    d.review_note,
    d.object_path,
    coalesce(
      d.uploaded_at,
      case when dt.document_type = 'KTP' then w.ktp_verified_at else w.kk_verified_at end
    ),
    d.reviewed_at
  from resident_accounts r
  cross join document_types dt
  left join public.warga w on w.id = r.linked_warga_id
  left join public.resident_documents d
    on d.user_id = r.account_id
   and d.document_type = dt.document_type
  where r.resident_house_id = requested_house_id
  order by r.account_resident_type, r.account_full_name, dt.document_type;
end;
$$;

revoke all on function public.save_resident_document(text, text) from public, anon;
grant execute on function public.save_resident_document(text, text) to authenticated;
revoke all on function public.submit_resident_document_physical(text, uuid, bigint, bigint, boolean) from public, anon;
grant execute on function public.submit_resident_document_physical(text, uuid, bigint, bigint, boolean) to authenticated;
revoke all on function public.get_house_resident_document_status(bigint) from public, anon;
grant execute on function public.get_house_resident_document_status(bigint) to authenticated;
revoke all on function public.review_resident_document(bigint, text, text) from public, anon;
grant execute on function public.review_resident_document(bigint, text, text) to authenticated;
revoke all on function public.set_warga_doc_verification(bigint, boolean, boolean, bigint) from public, anon, authenticated;

notify pgrst, 'reload schema';
