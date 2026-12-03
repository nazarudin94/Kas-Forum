-- Samakan pergantian periode tagihan dengan waktu lokal Indonesia (WIB).
-- Berlaku selama fungsi berjalan; konfigurasi timezone koneksi tidak diubah.
alter function public.create_fund(text, text, bigint, text, date, date, smallint, text)
  set timezone to 'Asia/Jakarta';

alter function public.update_fund(bigint, text, text, bigint, text, date, date, smallint, text)
  set timezone to 'Asia/Jakarta';

alter function public.sync_resident_bills()
  set timezone to 'Asia/Jakarta';

alter function public.save_house_record(bigint, text, text, text, text)
  set timezone to 'Asia/Jakarta';

alter function public.get_unpaid_bills_for_cash()
  set timezone to 'Asia/Jakarta';
