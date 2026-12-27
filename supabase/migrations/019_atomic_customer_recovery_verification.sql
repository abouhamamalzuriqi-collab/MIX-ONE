-- MIX ONE: enforce verified ownership checks inside the database transaction.
-- Apply after 018_harden_customer_recovery_access.sql.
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
  if new.status = 'verified'
     and (
       old.status is distinct from new.status
       or old.verified_at is distinct from new.verified_at
       or old.verified_by is distinct from new.verified_by
     ) then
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
  end if;

  return new;
end;
$$;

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
