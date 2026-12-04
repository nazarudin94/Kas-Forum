do $$
begin
  if to_regprocedure('public.admin_create_user(text,text,text,bigint,bigint,boolean)') is not null then
    execute 'revoke all on function public.admin_create_user(text, text, text, bigint, bigint, boolean) from public, anon, authenticated';
    execute 'grant execute on function public.admin_create_user(text, text, text, bigint, bigint, boolean) to service_role';
  end if;
end $$;

notify pgrst, 'reload schema';
