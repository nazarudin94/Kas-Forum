alter table public.announcements
  add column if not exists event_date date,
  add column if not exists event_time text check (event_time is null or char_length(btrim(event_time)) <= 60),
  add column if not exists event_location text check (event_location is null or char_length(btrim(event_location)) <= 120);

notify pgrst, 'reload schema';
