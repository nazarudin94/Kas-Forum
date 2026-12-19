-- Perluas public.push_subscriptions agar mendukung Web Push (PWA) dan FCM (APK Android) sekaligus.

alter table public.push_subscriptions
  add column if not exists platform text not null default 'web',
  add column if not exists fcm_token text;

alter table public.push_subscriptions
  alter column p256dh drop not null,
  alter column auth drop not null;

alter table public.push_subscriptions
  drop constraint if exists push_subscriptions_p256dh_check,
  drop constraint if exists push_subscriptions_auth_check,
  drop constraint if exists push_subscriptions_platform_check,
  drop constraint if exists push_subscriptions_platform_fields_check;

alter table public.push_subscriptions
  add constraint push_subscriptions_platform_check
    check (platform in ('web', 'fcm')),
  add constraint push_subscriptions_platform_fields_check
    check (
      (
        platform = 'web'
        and p256dh is not null and char_length(btrim(p256dh)) between 10 and 512
        and auth is not null and char_length(btrim(auth)) between 8 and 256
      )
      or (
        platform = 'fcm'
        and fcm_token is not null and char_length(btrim(fcm_token)) between 20 and 4096
      )
    );

create unique index if not exists push_subscriptions_fcm_token_uidx
  on public.push_subscriptions (fcm_token)
  where fcm_token is not null;

notify pgrst, 'reload schema';
