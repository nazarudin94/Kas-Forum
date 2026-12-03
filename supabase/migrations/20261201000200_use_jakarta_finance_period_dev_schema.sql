-- Local frontend uses schema "dev"; apply the same function timezone there
-- when the development schema is present.
do $$
begin
  if to_regprocedure('dev.create_fund(text,text,bigint,text,date,date,smallint,text)') is not null then
    execute 'alter function dev.create_fund(text, text, bigint, text, date, date, smallint, text) set timezone to ''Asia/Jakarta''';
  end if;

  if to_regprocedure('dev.update_fund(bigint,text,text,bigint,text,date,date,smallint,text)') is not null then
    execute 'alter function dev.update_fund(bigint, text, text, bigint, text, date, date, smallint, text) set timezone to ''Asia/Jakarta''';
  end if;

  if to_regprocedure('dev.sync_resident_bills()') is not null then
    execute 'alter function dev.sync_resident_bills() set timezone to ''Asia/Jakarta''';
  end if;

  if to_regprocedure('dev.save_house_record(bigint,text,text,text,text,text)') is not null then
    execute 'alter function dev.save_house_record(bigint, text, text, text, text, text) set timezone to ''Asia/Jakarta''';
  end if;

  if to_regprocedure('dev.get_unpaid_bills_for_cash()') is not null then
    execute 'alter function dev.get_unpaid_bills_for_cash() set timezone to ''Asia/Jakarta''';
  end if;
end;
$$;
