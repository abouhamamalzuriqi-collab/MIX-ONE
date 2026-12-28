begin;

select plan(5);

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

select ok(
  exists (
    select 1
    from pg_catalog.pg_trigger t
    join pg_catalog.pg_class c on c.oid=t.tgrelid
    join pg_catalog.pg_namespace n on n.oid=c.relnamespace
    join pg_catalog.pg_proc p on p.oid=t.tgfoid
    where n.nspname='public'
      and c.relname='profiles'
      and t.tgname='mixone_guard_customer_phone_change_trigger'
      and p.proname='mixone_guard_customer_phone_change'
      and not t.tgisinternal
  ),
  'verified phone guard trigger is attached to customer profiles'
);

select * from finish();
rollback;
