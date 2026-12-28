begin;

select plan(4);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public'
      and p.proname='mixone_guard_customer_phone_change'
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'customer phone guard pins an empty search_path'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public'
      and p.proname='mixone_sync_verified_customer_phone'
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'verified phone sync SECURITY DEFINER RPC pins an empty search_path'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public'
      and p.proname='mixone_claim_legacy_orders_by_phone'
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'legacy order claim SECURITY DEFINER RPC pins an empty search_path'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public'
      and p.proname='mixone_normalize_phone'
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'phone normalizer pins an empty search_path'
);

select * from finish();
rollback;
