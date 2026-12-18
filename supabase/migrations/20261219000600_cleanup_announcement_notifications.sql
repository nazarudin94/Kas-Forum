-- Tautkan notifikasi pengumuman ke baris announcements agar ikut terhapus otomatis
alter table public.notifications
  add column if not exists announcement_id bigint
    references public.announcements(id) on delete cascade;

create index if not exists notifications_announcement_id_idx
  on public.notifications (announcement_id)
  where announcement_id is not null;

-- Perbarui trigger insert agar menyimpan announcement_id
create or replace function public.notify_on_announcement_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.is_active then
    insert into public.notifications (
      user_id,
      title,
      body,
      category,
      target_tab,
      announcement_id
    )
    select distinct u.id,
           left('Pengumuman: ' || new.title, 140),
           left(new.content, 180),
           'ANNOUNCEMENT',
           'announcements',
           new.id
    from public.users u
    join public.role_menus rm on rm.role_id = u.role_id
    join public.menus m on m.id = rm.menu_id
    where u.is_active
      and m.menu_key = 'announcements'
      and rm.can_view
      and (new.created_by is null or u.id <> new.created_by);
  end if;
  return new;
end;
$$;

revoke all on function public.notify_on_announcement_insert() from public, anon, authenticated;

-- Fallback untuk pengumuman lama yang notifikasinya belum memiliki announcement_id
create or replace function public.cleanup_notifications_on_announcement_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.notifications
  where announcement_id is null
    and category = 'ANNOUNCEMENT'
    and target_tab = 'announcements'
    and title = left('Pengumuman: ' || old.title, 140)
    and created_at >= old.created_at - interval '1 minute';
  return old;
end;
$$;

revoke all on function public.cleanup_notifications_on_announcement_delete() from public, anon, authenticated;

drop trigger if exists announcements_cleanup_notifications on public.announcements;
create trigger announcements_cleanup_notifications
before delete on public.announcements
for each row execute function public.cleanup_notifications_on_announcement_delete();

notify pgrst, 'reload schema';
