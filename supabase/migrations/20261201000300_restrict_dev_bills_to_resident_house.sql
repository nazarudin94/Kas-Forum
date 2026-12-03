-- Limit resident bill visibility in the development schema to their own house.
do $$
begin
  if to_regclass('dev.bills') is not null then
    execute 'drop policy if exists "dev_bills_select" on dev.bills';
    execute $policy$
      create policy "dev_bills_select" on dev.bills for select to authenticated
      using (
        dev.has_menu_permission('review', 'view')
        or dev.has_menu_permission('funds', 'view')
        or dev.has_menu_permission('arrears', 'view')
        or (
          dev.has_menu_permission('bills', 'view')
          and house_id = dev.current_warga_house_id()
        )
      )
    $policy$;
  end if;
end;
$$;
