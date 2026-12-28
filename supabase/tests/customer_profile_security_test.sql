begin;

select plan(13);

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
      and position('raw_user_meta_data ->> ''phone''' in p.prosrc) > 0
  ),
  'new-user trigger stores the submitted phone for temporary password signup'
);


select ok(
  not has_function_privilege('anon', 'public.handle_new_user()', 'execute')
  and not has_function_privilege('authenticated', 'public.handle_new_user()', 'execute'),
  'new-user trigger cannot be invoked through the client API'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_set_order_customer()', 'execute')
  and not has_function_privilege('authenticated', 'public.mixone_set_order_customer()', 'execute'),
  'order ownership trigger cannot be invoked through the client API'
);

select ok(
  not exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='mixone_attach_order_customer'
      and (has_function_privilege('anon', p.oid, 'execute')
        or has_function_privilege('authenticated', p.oid, 'execute'))
  ),
  'legacy order trigger has no client API execution grant'
);

select ok(
  not has_function_privilege('anon', 'public.is_admin()', 'execute')
  and has_function_privilege('authenticated', 'public.is_admin()', 'execute'),
  'admin predicate is available to authenticated RLS but not anonymous clients'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_update_my_profile(text,text,text,text,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.mixone_update_my_profile(text,text,text,text,text,text)', 'execute'),
  'obsolete profile RPC is no longer callable through the client API'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname='public' and p.proname='set_updated_at'
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
      and not has_function_privilege('anon', p.oid, 'execute')
      and not has_function_privilege('authenticated', p.oid, 'execute')
  ),
  'shared timestamp trigger pins search_path and is not a client RPC'
);

select ok(
  not exists (
    select 1
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef
      and p.proname <> 'mixone_submit_account_recovery_request'
      and has_function_privilege('anon', p.oid, 'execute')
  ),
  'no public SECURITY DEFINER routine is executable by anonymous clients except the intentional recovery submission RPC'
);


select ok(
  not exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_submit_account_recovery_request'
      and p.proargtypes = '25 25'::oidvector
  )
  or (
    has_function_privilege(
      'anon',
      'public.mixone_submit_account_recovery_request(text,text)',
      'execute'
    )
    and has_function_privilege(
      'authenticated',
      'public.mixone_submit_account_recovery_request(text,text)',
      'execute'
    )
  ),
  'recovery submission is public only when installed and remains callable by intended client roles'
);

select * from finish();
rollback;
