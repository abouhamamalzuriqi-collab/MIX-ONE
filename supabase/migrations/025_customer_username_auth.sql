-- Customer username/password authentication support.
-- Provision the private schema and username map on fresh databases while
-- preserving the existing production table and its customer mappings.
create schema if not exists private;

create table if not exists private.customer_login_names (
  username_norm text primary key,
  username_display text not null,
  user_id uuid not null unique references auth.users(id) on delete cascade,
  login_email text not null unique,
  created_at timestamptz not null default now(),
  constraint customer_login_names_username_length
    check (char_length(username_norm) >= 2 and char_length(username_norm) <= 100)
);

alter table private.customer_login_names enable row level security;
revoke all on table private.customer_login_names from public, anon, authenticated, service_role;
grant usage on schema private to service_role;
grant all on table private.customer_login_names to service_role;

create table if not exists private.customer_auth_attempts (
  id bigint generated always as identity primary key,
  ip_hash text not null,
  identity_hash text not null,
  created_at timestamptz not null default now()
);

create index if not exists customer_auth_attempts_created_at_idx
  on private.customer_auth_attempts (created_at);
create index if not exists customer_auth_attempts_ip_created_at_idx
  on private.customer_auth_attempts (ip_hash, created_at);
create index if not exists customer_auth_attempts_identity_created_at_idx
  on private.customer_auth_attempts (identity_hash, created_at);

alter table private.customer_auth_attempts enable row level security;
revoke all on table private.customer_auth_attempts from public, anon, authenticated, service_role;
grant usage on schema private to service_role;
grant all on table private.customer_auth_attempts to service_role;
grant usage, select on sequence private.customer_auth_attempts_id_seq to service_role;

comment on table private.customer_auth_attempts is
  'Hashed identifiers for customer-auth endpoint throttling; contains no raw usernames or IP addresses.';

-- The Edge Function calls these narrowly-scoped RPCs with its server-only key.
-- The private mapping table is never exposed through the Data API.
create or replace function public.mixone_customer_auth_find_login(p_username_norm text)
returns table(user_id uuid, login_email text)
language sql
security definer
set search_path = ''
as $$
  select m.user_id, m.login_email
  from private.customer_login_names as m
  where m.username_norm = p_username_norm
  limit 1;
$$;

create or replace function public.mixone_customer_auth_add_login(
  p_user_id uuid,
  p_username_norm text,
  p_username_display text,
  p_login_email text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into private.customer_login_names
    (user_id, username_norm, username_display, login_email)
  values
    (p_user_id, p_username_norm, p_username_display, p_login_email);
  return true;
exception
  when unique_violation then return false;
end;
$$;

create or replace function public.mixone_customer_auth_remove_login(p_user_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from private.customer_login_names where user_id = p_user_id;
$$;

create or replace function public.mixone_customer_auth_throttle(
  p_ip_hash text,
  p_identity_hash text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ip_count bigint;
  v_identity_count bigint;
begin
  delete from private.customer_auth_attempts
  where created_at < now() - interval '1 day';

  insert into private.customer_auth_attempts (ip_hash, identity_hash)
  values (p_ip_hash, p_identity_hash);

  select count(*) into v_ip_count
  from private.customer_auth_attempts
  where ip_hash = p_ip_hash and created_at >= now() - interval '15 minutes';

  select count(*) into v_identity_count
  from private.customer_auth_attempts
  where identity_hash = p_identity_hash and created_at >= now() - interval '15 minutes';

  return v_ip_count <= 12 and v_identity_count <= 8;
end;
$$;

revoke all on function public.mixone_customer_auth_find_login(text) from public, anon, authenticated;
revoke all on function public.mixone_customer_auth_add_login(uuid,text,text,text) from public, anon, authenticated;
revoke all on function public.mixone_customer_auth_remove_login(uuid) from public, anon, authenticated;
revoke all on function public.mixone_customer_auth_throttle(text,text) from public, anon, authenticated;
grant execute on function public.mixone_customer_auth_find_login(text) to service_role;
grant execute on function public.mixone_customer_auth_add_login(uuid,text,text,text) to service_role;
grant execute on function public.mixone_customer_auth_remove_login(uuid) to service_role;
grant execute on function public.mixone_customer_auth_throttle(text,text) to service_role;

-- Keep the private login identifier synchronized when a customer changes their name.
create or replace function private.mixone_sync_customer_login_name()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
begin
  v_username := lower(regexp_replace(normalize(btrim(new.display_name), NFKC), '\s+', ' ', 'g'));
  if char_length(v_username) < 2 or char_length(v_username) > 100 then
    raise exception 'اسم العميل يجب أن يكون بين حرفين و100 حرف';
  end if;

  update private.customer_login_names
  set username_norm = v_username,
      username_display = btrim(new.display_name)
  where user_id = new.id;

  return new;
end;
$$;

revoke all on function private.mixone_sync_customer_login_name() from public, anon, authenticated;

drop trigger if exists profiles_sync_customer_login_name on public.profiles;
create trigger profiles_sync_customer_login_name
before update of display_name on public.profiles
for each row
when (old.display_name is distinct from new.display_name)
execute function private.mixone_sync_customer_login_name();
