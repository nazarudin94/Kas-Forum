insert into public.roles (role_key, name) values
  ('WARGA', 'Warga'),
  ('BENDAHARA', 'Bendahara'),
  ('KETUA', 'Ketua'),
  ('SEKRETARIS', 'Sekretaris'),
  ('ADMIN', 'Administrator')
on conflict (role_key) do update set name = excluded.name;

insert into public.menus (menu_key, label, path, sort_order) values
  ('overview', 'Ringkasan', '/dashboard', 10),
  ('bills', 'Tagihan saya', '/dashboard/warga', 20),
  ('expenses', 'Pengeluaran', '/dashboard/expenses', 30),
  ('profile', 'Profil saya', '/dashboard/warga/profile', 35),
  ('pengurus', 'Pengurus', '/dashboard/warga/pengurus', 36),
  ('review', 'Verifikasi', '/dashboard/bendahara/review', 40),
  ('funds', 'Pos & tagihan', '/dashboard/bendahara/funds', 50),
  ('income', 'Pemasukan', '/dashboard/bendahara/income', 60),
  ('ledger', 'Buku Kas Umum', '/dashboard/ledger', 62),
  ('ronda', 'Jadwal Ronda', '/dashboard/ronda', 65),
  ('announcements', 'Pengumuman', '/dashboard/announcements', 68),
  ('arrears', 'Rekap rumah', '/dashboard/ketua/arrears', 70),
  ('verification', 'Log verifikasi', '/dashboard/ketua/verification', 80),
  ('export', 'Unduh Laporan (PDF & CSV)', '#export', 85),
  ('rbac', 'Manajemen RBAC', '/dashboard/admin/rbac', 90),
  ('role_menu', 'Role Menu', '/dashboard/admin/role-menu', 100),
  ('user_password_reset', 'Reset Password Warga', '#password-reset', 110)
on conflict (menu_key) do update
set label = excluded.label, path = excluded.path, sort_order = excluded.sort_order;

with permissions(role_key, menu_key, can_view, can_create, can_update, can_delete) as (
  values
    ('WARGA', 'overview', true, false, false, false),
    ('WARGA', 'bills', true, true, false, false),
    ('WARGA', 'expenses', true, false, false, false),
    ('WARGA', 'profile', true, false, true, false),
    ('WARGA', 'pengurus', true, false, false, false),
    ('WARGA', 'announcements', true, false, false, false),
    ('WARGA', 'ledger', true, false, false, false),
    ('BENDAHARA', 'overview', true, false, false, false),
    ('BENDAHARA', 'review', true, true, true, false),
    ('BENDAHARA', 'funds', true, true, true, true),
    ('BENDAHARA', 'expenses', true, true, true, false),
    ('BENDAHARA', 'income', true, true, false, false),
    ('BENDAHARA', 'ronda', true, false, false, false),
    ('BENDAHARA', 'announcements', true, false, false, false),
    ('BENDAHARA', 'ledger', true, false, false, false),
    ('BENDAHARA', 'export', true, false, false, false),
    ('KETUA', 'overview', true, false, false, false),
    ('KETUA', 'ronda', true, true, true, true),
    ('KETUA', 'announcements', true, true, true, true),
    ('KETUA', 'ledger', true, false, false, false),
    ('KETUA', 'arrears', true, true, true, true),
    ('KETUA', 'expenses', true, false, false, false),
    ('KETUA', 'verification', true, false, false, false),
    ('KETUA', 'export', true, false, false, false),
    ('SEKRETARIS', 'overview', true, false, false, false),
    ('SEKRETARIS', 'pengurus', true, true, true, true),
    ('SEKRETARIS', 'ronda', true, true, true, true),
    ('SEKRETARIS', 'announcements', true, true, true, true),
    ('SEKRETARIS', 'ledger', true, false, false, false),
    ('SEKRETARIS', 'arrears', true, true, true, true),
    ('SEKRETARIS', 'user_password_reset', true, true, false, false),
    ('SEKRETARIS', 'expenses', true, false, false, false),
    ('SEKRETARIS', 'export', true, false, false, false),
    ('ADMIN', 'rbac', true, true, true, true),
    ('ADMIN', 'role_menu', true, true, true, false)
)
insert into public.role_menus (role_id, menu_id, can_view, can_create, can_update, can_delete)
select r.id, m.id, p.can_view, p.can_create, p.can_update, p.can_delete
from permissions p
join public.roles r on r.role_key = p.role_key
join public.menus m on m.menu_key = p.menu_key
on conflict (role_id, menu_id) do update set
  can_view = excluded.can_view,
  can_create = excluded.can_create,
  can_update = excluded.can_update,
  can_delete = excluded.can_delete;
