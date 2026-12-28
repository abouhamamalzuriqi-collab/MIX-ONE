begin;

select plan(5);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public' and p.proname='handle_new_user'
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'new-user trigger pins an empty search_path'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public' and p.proname='mixone_update_my_profile_v2'
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'customer profile RPC pins an empty search_path'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public' and p.proname='mixone_validate_customer_message'
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'customer message trigger pins an empty search_path'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public' and p.proname='mixone_update_my_profile_v2'
      and position('is distinct from public.mixone_normalize_phone(v_current_phone)' in p.prosrc) > 0
      and position('phone =' in p.prosrc) = 0
      and position('role =' in pg_catalog.lower(p.prosrc)) = 0
  ),
  'profile RPC cannot change phone identity or customer role'
);


select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public' and p.proname='handle_new_user'
      and position('new.phone_confirmed_at is not null' in p.prosrc) > 0
      and position('raw_user_meta_data ->> ''phone''' in p.prosrc) = 0
  ),
  'new-user trigger only copies Auth-confirmed phone numbers'
);

select * from finish();
rollback;
