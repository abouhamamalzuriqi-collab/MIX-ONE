begin;

select plan(2);

select ok(
  exists (
    select 1
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_submit_account_recovery_request'
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'public recovery submission SECURITY DEFINER RPC pins an empty search_path'
);

select ok(
  has_function_privilege(
    'anon',
    'public.mixone_submit_account_recovery_request(text,text)',
    'execute'
  )
  and has_function_privilege(
    'authenticated',
    'public.mixone_submit_account_recovery_request(text,text)',
    'execute'
  ),
  'anonymous customers and authenticated users retain the intended submission access'
);

select * from finish();

rollback;
