begin;

select plan(20);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_verify_customer_recovery_request'
      and pg_get_function_identity_arguments(p.oid) = 'p_request_id uuid, p_admin_notes text'
  ),
  'atomic customer recovery verification RPC exists'
);

select ok(
  (select p.prosecdef
   from pg_proc p
   join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'mixone_verify_customer_recovery_request'),
  'verification RPC runs with SECURITY DEFINER'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_verify_customer_recovery_request'
      and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'
  ),
  'verification RPC pins an empty search_path'
);

select ok(
  not has_function_privilege(
    'anon',
    'public.mixone_verify_customer_recovery_request(uuid,text)',
    'execute'
  ),
  'anon cannot execute the verification RPC'
);

select ok(
  has_function_privilege(
    'authenticated',
    'public.mixone_verify_customer_recovery_request(uuid,text)',
    'execute'
  ),
  'authenticated can invoke the RPC and database admin checks authorize it'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%for share%'
  ),
  'verification guard locks the matching customer profile during the check'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%old.status <> ''processing''%'
  ),
  'verification guard requires the request to be in manual processing first'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%old.admin_notes is distinct from new.admin_notes%'
  ),
  'verification audit details cannot be edited after approval'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%new.verified_customer_id := v_profile_id%'
  ),
  'verification stores the exact matched customer profile ID'
);

select ok(
  exists (
    select 1
    from pg_constraint
    where conrelid = 'public.customer_recovery_requests'::regclass
      and conname = 'customer_recovery_verified_audit_check'
  ),
  'verified recovery rows require timestamp, verifier, and exact customer ID'
);

set local role authenticated;
set local request.jwt.claim.sub = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';

select throws_ok(
  $sql$select public.mixone_verify_customer_recovery_request(
      'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid,
      'تمت مراجعة ملكية الهاتف يدوياً'
    )$sql$,
  'P0001',
  'غير مصرح: اعتماد ملكية الحساب متاح للمدير فقط',
  'a signed-in non-admin cannot verify a recovery request'
);

reset role;

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%old.verified_at is not null%'
  ),
  'verified audit fields stay immutable after the request is resolved'
);

select ok(
  not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.customer_recovery_requests'::regclass
      and conname = 'customer_recovery_requests_verified_by_fkey'
  ),
  'verifier ID remains as audit data if the admin Auth user is deleted'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%لا يمكن تسجيل بيانات التحقق قبل اعتماد الطلب%'
  ),
  'verification audit fields cannot be set before the request is approved'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%old.status = ''verified'' and new.status not in (''verified'', ''resolved'')%'
  ),
  'verified requests cannot be reverted to pending or processing'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%old.status = ''resolved'' and new.status is distinct from ''resolved''%'
  ),
  'resolved requests cannot be reopened'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%new.status <> ''resolved''%'
  ),
  'a verified recovery request cannot be reopened or moved to another status except resolved'
);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_guard_customer_recovery_verification'
      and pg_get_functiondef(p.oid) ilike '%old.request_type is distinct from new.request_type%'
  ),
  'original phone, request type, and submission time cannot be rewritten'
);

select ok(
  not exists (
    select 1
    from public.customer_recovery_requests
    where status = 'verified'
      and (
        verified_at is null
        or verified_by is null
        or verified_customer_id is null
      )
  ),
  'no legacy recovery request remains verified without a complete audit trail'
);

select ok(
  exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'customer_recovery_requests'
      and t.tgname = 'mixone_guard_customer_recovery_verification_trigger'
      and not t.tgisinternal
  ),
  'verification guard trigger is installed on the recovery table'
);

select * from finish();

rollback;
