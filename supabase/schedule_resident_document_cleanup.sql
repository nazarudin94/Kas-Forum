-- Sebelum menjalankan skrip ini, simpan URL project, anon key, dan cleanup token di Vault:
-- select vault.create_secret('https://<project-ref>.supabase.co', 'resident_document_cleanup_url');
-- select vault.create_secret('<anon_key>', 'resident_document_cleanup_anon_key');
-- select vault.create_secret('<cleanup_secret>', 'resident_document_cleanup_token');
-- Set cleanup_secret yang sama sebagai Edge Function secret RESIDENT_DOCUMENT_CLEANUP_SECRET.
-- Gunakan token acak khusus cleanup; jangan gunakan atau menaruh service_role key di header cron.

create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;

do $$
begin
  if not exists (
    select 1 from vault.decrypted_secrets
    where name = 'resident_document_cleanup_url'
  ) or not exists (
    select 1 from vault.decrypted_secrets
    where name = 'resident_document_cleanup_anon_key'
  ) or not exists (
    select 1 from vault.decrypted_secrets
    where name = 'resident_document_cleanup_token'
  ) then
    raise exception 'Simpan URL project, anon key, dan cleanup token ke Supabase Vault terlebih dahulu.';
  end if;
end $$;

select cron.unschedule(jobid)
from cron.job
where jobname = 'resident-documents-cleanup';

select cron.schedule(
  'resident-documents-cleanup',
  '0 18 * * *',
  $job$
    select net.http_post(
      url := (
        select decrypted_secret
        from vault.decrypted_secrets
        where name = 'resident_document_cleanup_url'
      ) || '/functions/v1/resident-document-cleanup',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'apikey', (
          select decrypted_secret
          from vault.decrypted_secrets
          where name = 'resident_document_cleanup_anon_key'
        ),
        'x-cleanup-secret', (
          select decrypted_secret
          from vault.decrypted_secrets
          where name = 'resident_document_cleanup_token'
        )
      ),
      body := jsonb_build_object(
        'schemas',
        coalesce(
          (
            select jsonb_agg(nspname order by nspname)
            from pg_namespace
            where nspname = 'public'
              and to_regclass(format('%I.resident_documents', nspname)) is not null
          ),
          '[]'::jsonb
        )
      )
    );
  $job$
);
