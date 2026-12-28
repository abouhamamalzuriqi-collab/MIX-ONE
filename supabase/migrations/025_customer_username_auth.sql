-- Customer username/password authentication support.
-- The username-to-internal-auth-email mapping is backend-only; no email is collected from customers.
create table if not exists public.customer_login_map (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username_normalized text not null unique,
  auth_email text not null unique,
  created_at timestamptz not null default now(),
  constraint customer_login_map_username_length check (char_length(username_normalized) between 2 and 100)
);

create table if not exists public.customer_auth_attempts (
  id bigint generated always as identity primary key,
  ip_hash text not null,
  identity_hash text not null,
  created_at timestamptz not null default now()
);

create index if not exists customer_auth_attempts_created_at_idx
  on public.customer_auth_attempts (created_at);
create index if not exists customer_auth_attempts_ip_created_at_idx
  on public.customer_auth_attempts (ip_hash, created_at);
create index if not exists customer_auth_attempts_identity_created_at_idx
  on public.customer_auth_attempts (identity_hash, created_at);

alter table public.customer_login_map enable row level security;
alter table public.customer_auth_attempts enable row level security;

revoke all on table public.customer_login_map from anon, authenticated;
revoke all on table public.customer_auth_attempts from anon, authenticated;
grant all on table public.customer_login_map to service_role;
grant all on table public.customer_auth_attempts to service_role;
grant usage, select on sequence public.customer_auth_attempts_id_seq to service_role;

comment on table public.customer_login_map is
  'Backend-only mapping from normalized customer username to an internal Supabase Auth email. Never expose through client APIs.';
comment on table public.customer_auth_attempts is
  'Hashed identifiers for customer-auth endpoint throttling; contains no raw usernames or IP addresses.';
