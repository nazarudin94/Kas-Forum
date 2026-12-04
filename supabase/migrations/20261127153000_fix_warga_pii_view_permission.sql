-- Migration: Perbaiki permission denied for table warga_pii
-- Penyebab: View v_house_arrears dibuat dengan 'security_invoker = true' dan langsung JOIN ke public.warga_pii
-- Karena public.warga_pii memiliki 'revoke all from public, anon, authenticated',
-- pemanggil authenticated diblokir oleh Postgres saat query ke view.
-- Solusi:
-- 1. Berikan helper security definer app_private.get_warga_phone_masked(target_warga_id)
-- 2. Hapus direct JOIN ke public.warga_pii di v_house_arrears, gantikan dengan pemanggilan helper app_private
-- 3. Berikan grant execute pada helper yang diperlukan
-- Dibuat: 2026-11-27

-- ─── 1. Helper Masked Phone (Security Definer) ───────────────────────────────
create or replace function app_private.get_warga_phone_masked(target_warga_id bigint)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_user_id uuid := auth.uid();
  masked text;
begin
  if caller_user_id is null then
    return null;
  end if;

  select phone_masked into masked
  from public.warga_pii
  where warga_id = target_warga_id;

  return masked;
end;
$$;

-- ─── 2. Update Helper get_warga_phone_for_manager ────────────────────────────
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

  -- Boleh jika pengurus dengan permission arrears (Ketua, Admin, dsb)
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

-- Izinkan authenticated menjalankan fungsi helper yang dipanggil dari view/RPC
grant execute on function app_private.get_warga_phone_masked(bigint) to authenticated;
grant execute on function app_private.get_warga_phone_for_manager(bigint) to authenticated;

-- ─── 3. Recreate View v_house_arrears tanpa Direct JOIN ke warga_pii ──────────
drop view if exists public.v_house_arrears;

create or replace view public.v_house_arrears with (security_invoker = true) as
select h.id as house_id,
       h.house_code,
       h.block_code,
       h.house_number,
       h.is_active,
       h.occupancy_status,
       w.head_name,
       app_private.get_warga_phone_masked(w.id) as phone_masked,
       app_private.get_warga_phone_for_manager(w.id) as phone,
       cc.claim_code,
       public.house_has_user_account(h.id) as has_account,
       count(b.id) filter (where b.status in ('UNPAID', 'PENDING')) as outstanding_bill_count,
       coalesce(sum(b.amount_due) filter (where b.status in ('UNPAID', 'PENDING')), 0)::text as outstanding_amount
from public.houses h
join public.warga w on w.house_id = h.id
left join public.house_claim_codes cc on cc.house_id = h.id
left join public.bills b on b.house_id = h.id
group by h.id, h.house_code, h.block_code, h.house_number, h.is_active,
         h.occupancy_status, w.id, w.head_name, cc.claim_code;

grant select on public.v_house_arrears to authenticated;
