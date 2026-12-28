-- MIX ONE: record explicit manual ownership verification before disclosing
-- the email address associated with a legacy customer recovery request.
-- Apply after 014_customer_account_recovery.sql and the phone identity migrations.

alter table public.customer_recovery_requests
  add column if not exists verified_at timestamptz,
  add column if not exists verified_by uuid references auth.users(id) on delete set null;

alter table public.customer_recovery_requests
  drop constraint if exists customer_recovery_requests_status_check;

alter table public.customer_recovery_requests
  add constraint customer_recovery_requests_status_check
  check (status in ('pending', 'processing', 'verified', 'resolved'));

create index if not exists customer_recovery_requests_verified_by_idx
  on public.customer_recovery_requests(verified_by)
  where verified_by is not null;
