begin;

select plan(4);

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
  ),
  'profile RPC rejects phone identity changes and does not update profiles.phone'
);

select * from finish();
rollback;
