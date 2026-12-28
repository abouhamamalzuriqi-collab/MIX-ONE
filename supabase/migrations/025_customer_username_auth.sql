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

-- Keep the login identifier synchronized if a customer edits their display name.
-- A uniqueness conflict aborts the profile update, so two customers cannot claim the same normalized name.
create or replace function public.mixone_sync_customer_login_name()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_username text;
begin
  v_username := lower(regexp_replace(normalize(btrim(new.display_name), NFKC), '\\s+', ' ', 'g'));
  if char_length(v_username) < 2 or char_length(v_username) > 100 then
    raise exception 'اسم العميل يجب أن يكون بين حرفين و100 حرف';
  end if;

  update public.customer_login_map
  set username_normalized = v_username
  where user_id = new.id;

  return new;
end;
$$;

revoke all on function public.mixone_sync_customer_login_name() from public, anon, authenticated;

drop trigger if exists profiles_sync_customer_login_name on public.profiles;
create trigger profiles_sync_customer_login_name
before update of display_name on public.profiles
for each row
when (old.display_name is distinct from new.display_name)
execute function public.mixone_sync_customer_login_name();
