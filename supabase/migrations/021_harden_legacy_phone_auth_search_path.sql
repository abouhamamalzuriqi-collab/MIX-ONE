-- MIX ONE: pin search_path for legacy phone identity SECURITY DEFINER routines.
-- These routines were introduced in migration 015. Keep their behavior intact,
-- but prevent objects in writable schemas from shadowing names at execution.

alter function public.mixone_guard_customer_phone_change()
  set search_path = '';

alter function public.mixone_sync_verified_customer_phone()
  set search_path = '';

alter function public.mixone_claim_legacy_orders_by_phone()
  set search_path = '';

-- The normalizer is not SECURITY DEFINER, but pin it as well because it is
-- used by the privileged routines above and should resolve built-ins safely.
alter function public.mixone_normalize_phone(text)
  set search_path = '';
