-- MIX ONE: restrict customer recovery requests to the authenticated admin workflow.
-- Apply after 014_customer_account_recovery.sql and 017_verified_customer_recovery.sql.
-- RLS controls rows; these grants also remove unnecessary table access from anon/PUBLIC.

alter table public.customer_recovery_requests
  add column if not exists verified_customer_id uuid;

-- Keep this immutable ID as an audit reference even if the customer profile
-- is later deleted; the admin UI will hide the email if the profile is gone.

alter table public.customer_recovery_requests enable row level security;

revoke all on table public.customer_recovery_requests
  from public, anon, authenticated;

grant select, update on table public.customer_recovery_requests
  to authenticated;
