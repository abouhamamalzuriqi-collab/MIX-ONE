-- MIX ONE: make anonymous execution of SECURITY DEFINER routines opt-in.
-- Supabase projects can grant EXECUTE to anon directly on new public functions,
-- in addition to PostgreSQL's default PUBLIC grant. Remove both grants from
-- every public SECURITY DEFINER routine except the intentional recovery intake
-- endpoint. Existing authenticated grants are preserved.
--
-- The recovery endpoint is optional across deployed baselines. Resolve it
-- conditionally so this migration can also run where that RPC is not installed.
do $$
declare
  v_function record;
  v_recovery_function oid :=
    pg_catalog.to_regprocedure('public.mixone_submit_account_recovery_request(text,text)');
begin
  for v_function in
    select p.oid::regprocedure as signature
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef
      and (v_recovery_function is null or p.oid <> v_recovery_function)
  loop
    execute pg_catalog.format(
      'revoke all on function %s from public, anon',
      v_function.signature
    );
  end loop;

  -- Only expose the recovery intake when the function actually exists.
  if v_recovery_function is not null then
    execute pg_catalog.format(
      'grant execute on function %s to anon, authenticated',
      v_recovery_function::regprocedure
    );
  end if;

  -- is_admin() is called by authenticated RLS policies. A live baseline may
  -- have relied only on PUBLIC EXECUTE, which the loop above removes, so grant
  -- it explicitly to authenticated clients after revoking PUBLIC/anon.
  if pg_catalog.to_regprocedure('public.is_admin()') is not null then
    execute 'grant execute on function public.is_admin() to authenticated';
  end if;
end;
$$;
