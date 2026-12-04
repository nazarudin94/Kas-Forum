create or replace function app_private.mask_phone(raw_phone text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  digits text := regexp_replace(coalesce(raw_phone, ''), '[^0-9+]', '', 'g');
  len integer := length(digits);
begin
  if len <= 4 then
    return repeat('*', len);
  elsif len <= 7 then
    return substr(digits, 1, 2) || repeat('*', len - 4) || substr(digits, len - 1, 2);
  else
    return substr(digits, 1, 3) || repeat('*', greatest(len - 7, 4)) || substr(digits, len - 3, 4);
  end if;
end;
$$;

update public.warga_pii p
set phone_masked = app_private.mask_phone(app_private.decrypt_phone(p.warga_id))
where p.phone_masked is distinct from app_private.mask_phone(app_private.decrypt_phone(p.warga_id));
