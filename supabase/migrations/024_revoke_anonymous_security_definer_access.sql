-- MIX ONE: make anonymous execution of SECURITY DEFINER routines opt-in.
-- Supabase projects can grant EXECUTE to anon directly on new public functions,
-- in addition to PostgreSQL's default PUBLIC grant. Remove both grants from
-- every public SECURITY DEFINER routine except the intentional recovery intake
-- endpoint. Existing authenticated grants are preserved.
do $$
declare
  v_function record;
begin
  for v_function in
    select p.oid::regprocedure as signature
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef
      and p.oid <> 'public.mixone_submit_account_recovery_request(text,text)'::regprocedure
  loop
    execute pg_catalog.format(
      'revoke all on function %s from public, anon',
      v_function.signature
    );
  end loop;
end;
$$;

-- The unauthenticated customer recovery request is the sole intentional
-- SECURITY DEFINER API endpoint available to anonymous clients.
grant execute on function public.mixone_submit_account_recovery_request(text, text)
  to anon, authenticated;
