-- Migration: Berikan akses can_create pada menu 'bills' untuk role WARGA
-- agar warga dapat mengajukan pembayaran (submit_resident_payment)
-- Dibuat: 2026-11-27

update public.role_menus rm
set can_view = true,
    can_create = true
from public.roles r, public.menus m
where rm.role_id = r.id
  and rm.menu_id = m.id
  and r.role_key = 'WARGA'
  and m.menu_key = 'bills';

-- Pastikan juga can_delete untuk BENDAHARA pada menu 'funds' tetap aktif
update public.role_menus rm
set can_delete = true
from public.roles r, public.menus m
where rm.role_id = r.id
  and rm.menu_id = m.id
  and r.role_key = 'BENDAHARA'
  and m.menu_key = 'funds';
