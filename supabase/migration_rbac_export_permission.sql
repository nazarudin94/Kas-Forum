-- =========================================================================
-- MIGRASI: Hak Akses RBAC untuk Fitur Unduh Laporan (PDF & CSV)
--          (Berlaku untuk Schema dev maupun public)
-- =========================================================================
-- Menambahkan item izin 'export' ("Unduh Laporan (PDF & CSV)") ke tabel menus
-- sehingga Administrator dapat mengatur di menu Role Menu siapa saja role yang
-- diizinkan menggunakan tombol Unduh PDF & Unduh CSV.
-- Default awal aktif untuk: BENDAHARA, KETUA, SEKRETARIS (nonaktif untuk WARGA,
-- namun Admin bebas mengaktifkan/menonaktifkan kapan saja di Role Menu).
-- =========================================================================

-- 1. Tambahkan menu 'export' pada schema dev & public
insert into dev.menus (menu_key, label, path, sort_order)
values ('export', 'Unduh Laporan (PDF & CSV)', '#export', 85)
on conflict (menu_key) do update set
  label = excluded.label,
  path = excluded.path,
  sort_order = excluded.sort_order;

insert into public.menus (menu_key, label, path, sort_order)
values ('export', 'Unduh Laporan (PDF & CSV)', '#export', 85)
on conflict (menu_key) do update set
  label = excluded.label,
  path = excluded.path,
  sort_order = excluded.sort_order;

-- 2. Atur permission awal pada dev.role_menus & public.role_menus
--    (ON CONFLICT DO NOTHING agar jika Admin sudah mengubah manual tidak tertimpa ulang)
insert into dev.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id,
       m.id,
       case when r.role_key in ('BENDAHARA', 'KETUA', 'SEKRETARIS') then true else false end,
       false,
       false,
       false
from dev.roles r
cross join dev.menus m
where m.menu_key = 'export'
on conflict (role_id, menu_id) do nothing;

insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id,
       m.id,
       case when r.role_key in ('BENDAHARA', 'KETUA', 'SEKRETARIS') then true else false end,
       false,
       false,
       false
from public.roles r
cross join public.menus m
where m.menu_key = 'export'
on conflict (role_id, menu_id) do nothing;

notify pgrst, 'reload schema';
notify pgrst, 'reload config';
