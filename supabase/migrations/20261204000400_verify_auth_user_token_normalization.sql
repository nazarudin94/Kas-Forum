create or replace function public.auth_user_tokens_are_normalized(requested_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from auth.users u
    where u.id = requested_user_id
      and u.confirmation_token is not null
      and u.recovery_token is not null
      and u.email_change_token_new is not null
      and u.email_change is not null
      and u.email_change_token_current is not null
      and u.phone_change is not null
      and u.phone_change_token is not null
      and u.reauthentication_token is not null
      and u.is_sso_user is not null
      and u.email_change_confirm_status is not null
  );
$$;

revoke all on function public.auth_user_tokens_are_normalized(uuid) from public, anon, authenticated;
grant execute on function public.auth_user_tokens_are_normalized(uuid) to service_role;
