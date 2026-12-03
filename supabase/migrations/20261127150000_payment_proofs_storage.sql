-- Migration: Supabase Storage Bucket Bukti Pembayaran & Akses Nomor HP Pengurus (UU PDP)
-- 1. Buat bucket privat 'payment-proofs' di Supabase Storage
-- 2. Kebijakan RLS storage.objects:
--    - Upload: authenticated users (warga/bendahara) ke folder mereka
--    - Select/Download: warga pemilik berkas atau pengurus (review, arrears, verification)
--    - Update/Delete: hanya pengunggah
-- 3. Akses No HP terenkripsi untuk pengurus yang berwenang (Ketua, Sekretaris/Bendahara, Admin)
--    - Helper app_private.get_warga_phone_for_manager
--    - Perbarui view v_house_arrears agar menyertakan phone_masked dan phone (jika caller memiliki hak akses arrears)
-- Dibuat: 2026-11-27

-- ─── 1. Storage Bucket payment-proofs ─────────────────────────────────────────
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'payment-proofs',
  'payment-proofs',
  false,
  5242880, -- 5 MB limit (foto kompresi WebP biasanya ~100 KB)
  array['image/webp', 'image/jpeg', 'image/png']
)
on conflict (id) do update set
  public = false,
  file_size_limit = 5242880,
  allowed_mime_types = array['image/webp', 'image/jpeg', 'image/png'];

-- ─── 2. Storage RLS Policies ──────────────────────────────────────────────────
-- Catatan: RLS pada storage.objects sudah aktif secara bawaan di Supabase.

-- Hapus policy lama jika ada
drop policy if exists "Authenticated users can upload payment proofs" on storage.objects;
drop policy if exists "Users and staff can view payment proofs" on storage.objects;
drop policy if exists "Uploaders can delete own payment proofs" on storage.objects;

-- Policy INSERT: Pengguna authenticated dapat mengunggah bukti pembayaran
-- File disimpan dengan pola: payment-proofs/<user_id>/<filename>
create policy "Authenticated users can upload payment proofs"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'payment-proofs'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

-- Policy SELECT: Pengguna dapat melihat bukti miliknya sendiri,
-- ATAU pengurus dengan akses review/arrears/income/expenses dapat melihat semua bukti pembayaran
create policy "Users and staff can view payment proofs"
on storage.objects for select to authenticated
using (
  bucket_id = 'payment-proofs'
  and (
    (storage.foldername(name))[1] = (select auth.uid())::text
    or public.has_menu_permission('review', 'view')
    or public.has_menu_permission('arrears', 'view')
    or public.has_menu_permission('expenses', 'view')
    or public.has_menu_permission('income', 'view')
  )
);

-- Policy DELETE: Pengunggah dapat menghapus file miliknya sendiri
create policy "Uploaders can delete own payment proofs"
on storage.objects for delete to authenticated
using (
  bucket_id = 'payment-proofs'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

-- ─── 3. Dekripsi No HP untuk Pengurus Berwenang (Ketua / Sekretaris / Admin) ───
-- UU PDP: Data no telepon tetap terenkripsi AES-256 di storage,
-- namun pengurus dengan akses rekap rumah (menu 'arrears') dapat membaca no telepon untuk keperluan operasional/urgent.
create or replace function app_private.get_warga_phone_for_manager(target_warga_id bigint)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
  caller_warga_id bigint;
  has_arrears_access boolean;
  enc_bytes bytea;
  enc_key text;
begin
  if caller_user_id is null then
    return null;
  end if;

  select warga_id into caller_warga_id
  from public.users
  where id = caller_user_id and is_active;

  -- Boleh jika pemilik data sendiri
  if caller_warga_id = target_warga_id then
    return app_private.decrypt_phone(target_warga_id);
  end if;

  -- Boleh jika pengurus dengan permission arrears (Ketua, Admin, Sekretaris yang ditugaskan)
  select public.has_menu_permission('arrears', 'view') into has_arrears_access;
  if not coalesce(has_arrears_access, false) then
    return null;
  end if;

  select phone_encrypted into enc_bytes
  from public.warga_pii
  where warga_id = target_warga_id;

  if enc_bytes is null then
    return null;
  end if;

  select secret_key into enc_key
  from app_private.pii_keys
  where key_name = 'warga_phone_aes256';

  return extensions.pgp_sym_decrypt(enc_bytes, enc_key);
end;
$$;

revoke all on function app_private.get_warga_phone_for_manager(bigint) from public, anon, authenticated;

-- ─── 4. Update View v_house_arrears ───────────────────────────────────────────
-- Sertakan phone_masked dan phone (didekripsi sesuai hak akses pengurus)
drop view if exists public.v_house_arrears;

create or replace view public.v_house_arrears with (security_invoker = true) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       w.head_name,
       wp.phone_masked,
       app_private.get_warga_phone_for_manager(w.id) as phone,
       cc.claim_code,
       public.house_has_user_account(h.id) as has_account,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from public.houses h
join public.warga w on w.house_id = h.id
left join public.warga_pii wp on wp.warga_id = w.id
left join public.house_claim_codes cc on cc.house_id = h.id
left join public.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.id, w.head_name, wp.phone_masked, cc.claim_code;

grant select on public.v_house_arrears to authenticated;
