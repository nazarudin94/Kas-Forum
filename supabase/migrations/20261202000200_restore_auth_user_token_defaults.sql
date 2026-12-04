-- Auth tables are owned by Supabase, so keep this to permitted row updates.
update auth.users
set confirmation_token = coalesce(confirmation_token, ''),
    recovery_token = coalesce(recovery_token, ''),
    email_change_token_new = coalesce(email_change_token_new, ''),
    email_change = coalesce(email_change, ''),
    email_change_token_current = coalesce(email_change_token_current, ''),
    phone_change = coalesce(phone_change, ''),
    phone_change_token = coalesce(phone_change_token, ''),
    reauthentication_token = coalesce(reauthentication_token, ''),
    is_sso_user = coalesce(is_sso_user, false),
    email_change_confirm_status = coalesce(email_change_confirm_status, 0)
where confirmation_token is null
   or recovery_token is null
   or email_change_token_new is null
   or email_change is null
   or email_change_token_current is null
   or phone_change is null
   or phone_change_token is null
   or reauthentication_token is null
   or is_sso_user is null
   or email_change_confirm_status is null;

create or replace function public.normalize_auth_user_tokens(requested_user_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update auth.users
  set confirmation_token = coalesce(confirmation_token, ''),
      recovery_token = coalesce(recovery_token, ''),
      email_change_token_new = coalesce(email_change_token_new, ''),
      email_change = coalesce(email_change, ''),
      email_change_token_current = coalesce(email_change_token_current, ''),
      phone_change = coalesce(phone_change, ''),
      phone_change_token = coalesce(phone_change_token, ''),
      reauthentication_token = coalesce(reauthentication_token, ''),
      is_sso_user = coalesce(is_sso_user, false),
      email_change_confirm_status = coalesce(email_change_confirm_status, 0)
  where id = requested_user_id
    and (confirmation_token is null
      or recovery_token is null
      or email_change_token_new is null
      or email_change is null
      or email_change_token_current is null
      or phone_change is null
      or phone_change_token is null
      or reauthentication_token is null
      or is_sso_user is null
      or email_change_confirm_status is null);
$$;

revoke all on function public.normalize_auth_user_tokens(uuid) from public, anon, authenticated;
grant execute on function public.normalize_auth_user_tokens(uuid) to service_role;

notify pgrst, 'reload schema';
