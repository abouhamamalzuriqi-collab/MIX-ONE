-- MIX ONE: enforce verified ownership checks inside the database transaction.
-- Apply after 015_passwordless_phone_accounts.sql, 016_unique_customer_phone.sql,
-- 017_verified_customer_recovery.sql, and 018_harden_customer_recovery_access.sql.
-- The client confirmation is not the security boundary: the database also
-- requires an admin session, a processing request, a sufficiently detailed
-- manual verification note, and exactly one matching customer profile.

create or replace function public.mixone_guard_customer_recovery_verification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_match_count integer := 0;
  v_profile_id uuid;
begin
  if old.phone is distinct from new.phone
     or old.request_type is distinct from new.request_type
     or old.created_at is distinct from new.created_at then
    raise exception 'لا يمكن تعديل بيانات الطلب الأصلية بعد استلامه';
  end if;

  if old.status = 'verified' and new.status not in ('verified', 'resolved') then
    raise exception 'لا يمكن إعادة طلب تم التحقق منه إلى حالة سابقة';
  end if;

  if old.status = 'resolved' and new.status is distinct from 'resolved' then
    raise exception 'لا يمكن إعادة فتح طلب استعادة مكتمل';
  end if;

  if old.verified_at is not null
     and (
       old.phone is distinct from new.phone
       or old.admin_notes is distinct from new.admin_notes
       or old.verified_at is distinct from new.verified_at
       or old.verified_by is distinct from new.verified_by
       or old.verified_customer_id is distinct from new.verified_customer_id
       or (old.status is distinct from new.status and new.status <> 'resolved')
     ) then
    raise exception 'لا يمكن تعديل بيانات التحقق بعد اعتماد ملكية الحساب';
  end if;

  if new.status <> 'verified'
     and old.verified_at is null
     and (
       new.verified_at is not null
       or new.verified_by is not null
       or new.verified_customer_id is not null
     ) then
    raise exception 'لا يمكن تسجيل بيانات التحقق قبل اعتماد الطلب';
  end if;

  if new.status = 'verified' and old.status is distinct from 'verified' then
    if old.status <> 'processing' then
      raise exception 'يجب أن يكون الطلب قيد التحقق اليدوي قبل اعتماده';
    end if;

    if auth.uid() is null or not public.is_admin() then
      raise exception 'غير مصرح: اعتماد ملكية الحساب متاح للمدير فقط';
    end if;

    if new.verified_by is distinct from auth.uid()
       or new.verified_at is null
       or length(trim(coalesce(new.admin_notes, ''))) < 10 then
      raise exception 'يلزم تسجيل المسؤول ووقت التحقق وملاحظة تحقق صحيحة';
    end if;

    -- Lock the matching profile while the recovery row is being verified so
    -- its phone cannot be changed between the ownership check and this update.
    for v_profile_id in
      select p.id
      from public.profiles p
      where p.role = 'customer'
        and public.mixone_normalize_phone(p.phone)
            = public.mixone_normalize_phone(new.phone)
      for share
    loop
      v_match_count := v_match_count + 1;
    end loop;

    if v_match_count <> 1 then
      raise exception 'لا يمكن اعتماد الطلب: يجب وجود حساب عميل واحد مطابق فقط لهذا الرقم';
    end if;

    -- Bind the approval to this exact profile, not to whichever profile may
    -- happen to carry the phone number in a future refresh.
    new.verified_customer_id := v_profile_id;
  end if;

  return new;
end;
$$;

-- Preserve the verifier UUID as audit data if the admin Auth user is later deleted.
-- The UUID is intentionally not a live foreign key after verification is introduced.
alter table public.customer_recovery_requests
  drop constraint if exists customer_recovery_requests_verified_by_fkey;

-- Older UI versions could set status='verified' without an audit trail.
-- Never treat those rows as verified under the stricter rules: return them to
-- manual review and require the admin to verify ownership again.
update public.customer_recovery_requests
set status = 'processing',
    verified_at = null,
    verified_by = null,
    verified_customer_id = null,
    admin_notes = concat_ws(
      ' — ',
      nullif(trim(admin_notes), ''),
      'إعادة التحقق مطلوبة: الاعتماد السابق لا يحتوي سجل تحقق مكتمل.'
    ),
    updated_at = pg_catalog.now()
where status = 'verified'
  and (
    verified_at is null
    or verified_by is null
    or verified_customer_id is null
  );

alter table public.customer_recovery_requests
  drop constraint if exists customer_recovery_verified_audit_check;

alter table public.customer_recovery_requests
  add constraint customer_recovery_verified_audit_check
  check (
    status <> 'verified'
    or (
      verified_at is not null
      and verified_by is not null
      and verified_customer_id is not null
    )
  );

revoke all on function public.mixone_guard_customer_recovery_verification()
  from public, anon, authenticated;

drop trigger if exists mixone_guard_customer_recovery_verification_trigger
  on public.customer_recovery_requests;

create trigger mixone_guard_customer_recovery_verification_trigger
before update on public.customer_recovery_requests
for each row
execute function public.mixone_guard_customer_recovery_verification();

create or replace function public.mixone_verify_customer_recovery_request(
  p_request_id uuid,
  p_admin_notes text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin_id uuid := auth.uid();
  v_updated_id uuid;
begin
  if v_admin_id is null or not public.is_admin() then
    raise exception 'غير مصرح: اعتماد ملكية الحساب متاح للمدير فقط';
  end if;

  if length(trim(coalesce(p_admin_notes, ''))) < 10 then
    raise exception 'سجّل ملاحظة توضح كيف تحققت الإدارة من ملكية رقم الهاتف';
  end if;

  update public.customer_recovery_requests
  set status = 'verified',
      admin_notes = trim(p_admin_notes),
      verified_at = pg_catalog.now(),
      verified_by = v_admin_id,
      updated_at = pg_catalog.now()
  where id = p_request_id
    and status = 'processing'
  returning id into v_updated_id;

  if v_updated_id is null then
    raise exception 'الطلب غير موجود أو لم يعد في حالة التحقق اليدوي';
  end if;

  return jsonb_build_object('verified', true, 'request_id', v_updated_id);
end;
$$;

revoke all on function public.mixone_verify_customer_recovery_request(uuid, text)
  from public, anon;
grant execute on function public.mixone_verify_customer_recovery_request(uuid, text)
  to authenticated;
