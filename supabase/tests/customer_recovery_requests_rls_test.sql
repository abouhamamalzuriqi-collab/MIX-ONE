begin;

select plan(10);

select ok(
  exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'customer_recovery_requests'
      and column_name = 'verified_customer_id'
  ),
  'verified recovery request stores the exact customer profile ID'
);

select ok(
  (select c.relrowsecurity
   from pg_class c
   where c.oid = 'public.customer_recovery_requests'::regclass),
  'customer recovery requests has RLS enabled'
);

select ok(
  not has_table_privilege('anon', 'public.customer_recovery_requests', 'select'),
  'anon cannot select recovery requests at the table privilege layer'
);

select ok(
  not has_table_privilege('anon', 'public.customer_recovery_requests', 'update'),
  'anon cannot update recovery requests at the table privilege layer'
);

select ok(
  has_table_privilege('authenticated', 'public.customer_recovery_requests', 'select'),
  'authenticated has the select grant required for the admin RLS policy'
);

select ok(
  has_table_privilege('authenticated', 'public.customer_recovery_requests', 'update'),
  'authenticated has the update grant required for the admin RLS policy'
);

select ok(
  not has_table_privilege('authenticated', 'public.customer_recovery_requests', 'insert')
  and not has_table_privilege('authenticated', 'public.customer_recovery_requests', 'delete'),
  'authenticated cannot insert or delete recovery requests directly'
);

select ok(
  not has_table_privilege('authenticated', 'public.customer_recovery_requests', 'truncate'),
  'authenticated cannot truncate recovery requests'
);

select ok(
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'customer_recovery_requests'
      and cmd = 'SELECT'
      and array_to_string(roles, ',') like '%authenticated%'
      and coalesce(qual, '') like '%is_admin%'
  ),
  'SELECT policy restricts visible requests to admins'
);

select ok(
  exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'customer_recovery_requests'
      and cmd = 'UPDATE'
      and array_to_string(roles, ',') like '%authenticated%'
      and coalesce(qual, '') like '%is_admin%'
      and coalesce(with_check, '') like '%is_admin%'
  ),
  'UPDATE policy restricts existing and resulting rows to admins'
);

select * from finish();

rollback;
