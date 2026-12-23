-- Pengaturan label header halaman Pengurus agar dapat dikelola dinamis (CRUD) per environment/client.

create table if not exists public.pengurus_header_settings (
  id smallint primary key default 1 check (id = 1),
  eyebrow_text text not null check (char_length(btrim(eyebrow_text)) between 1 and 120),
  title_text text not null check (char_length(btrim(title_text)) between 1 and 120),
  subtitle_text text not null default '' check (char_length(subtitle_text) <= 240),
  updated_at timestamptz not null default now()
);

alter table public.pengurus_header_settings enable row level security;
revoke all on public.pengurus_header_settings from public, anon;
grant select, insert, update, delete on public.pengurus_header_settings to authenticated, service_role;

drop policy if exists "pengurus header visible to permitted users" on public.pengurus_header_settings;
create policy "pengurus header visible to permitted users"
on public.pengurus_header_settings for select to authenticated
using (public.has_menu_permission('pengurus', 'view'));

drop policy if exists "pengurus header insert permission" on public.pengurus_header_settings;
create policy "pengurus header insert permission"
on public.pengurus_header_settings for insert to authenticated
with check (
  public.has_menu_permission('pengurus', 'create')
  or public.has_menu_permission('pengurus', 'update')
);

drop policy if exists "pengurus header update permission" on public.pengurus_header_settings;
create policy "pengurus header update permission"
on public.pengurus_header_settings for update to authenticated
using (public.has_menu_permission('pengurus', 'update'))
with check (public.has_menu_permission('pengurus', 'update'));

drop policy if exists "pengurus header delete permission" on public.pengurus_header_settings;
create policy "pengurus header delete permission"
on public.pengurus_header_settings for delete to authenticated
using (public.has_menu_permission('pengurus', 'delete'));

insert into public.pengurus_header_settings (id, eyebrow_text, title_text, subtitle_text)
values (
  1,
  'FORUM WARGA · BUANA CICALENGKA RAYA 2',
  'Pengurus Blok F&B',
  'Kenali pengurus dan hubungi mereka untuk keperluan warga.'
)
on conflict (id) do nothing;

notify pgrst, 'reload schema';
