-- MIX ONE: enforce one normalized phone number per customer profile.
-- Apply after 015_passwordless_phone_accounts.sql.
--
-- This migration intentionally stops with a clear error if legacy customer
-- profiles already contain duplicate normalized phone numbers. Resolve those
-- records manually before retrying; no customer data is changed or deleted here.

do $$
declare
  v_duplicate_groups integer;
begin
  select count(*)::integer
    into v_duplicate_groups
  from (
    select public.mixone_normalize_phone(phone) as normalized_phone
    from public.profiles
    where role = 'customer'
      and phone is not null
      and nullif(public.mixone_normalize_phone(phone), '') is not null
    group by public.mixone_normalize_phone(phone)
    having count(*) > 1
  ) duplicates;

  if v_duplicate_groups > 0 then
    raise exception
      'Cannot enforce unique customer phone numbers: % duplicate normalized phone group(s) exist. Review and resolve duplicate customer profiles, then rerun migration 016.',
      v_duplicate_groups;
  end if;
end;
$$;

create unique index if not exists profiles_customer_phone_normalized_uidx
  on public.profiles (public.mixone_normalize_phone(phone))
  where role = 'customer'
    and phone is not null
    and nullif(public.mixone_normalize_phone(phone), '') is not null;

-- Keep the expected Arabic conflict message if two accounts attempt to claim
-- the same normalized phone concurrently; the unique index is the final guard.
create or replace function public.mixone_sync_verified_customer_phone()
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_phone text;
  v_role text;
begin
  if v_user_id is null then
    raise exception 'يجب التحقق من رقم الهاتف أولاً';
  end if;

  select u.phone into v_phone
  from auth.users u
  where u.id = v_user_id
    and u.phone_confirmed_at is not null;

  if v_phone is null then
    raise exception 'رقم الهاتف غير مؤكد في نظام المصادقة';
  end if;

  select p.role into v_role
  from public.profiles p
  where p.id = v_user_id
  for update;

  if not found or v_role <> 'customer' then
    raise exception 'الحساب المحدد ليس حساب عميل';
  end if;

  begin
    update public.profiles
    set phone = v_phone
    where id = v_user_id;
  exception
    when unique_violation then
      raise exception 'رقم الهاتف مرتبط بملف عميل آخر. تواصل مع الإدارة لربط الحسابين بأمان';
  end;

  return jsonb_build_object('verified', true, 'phone', v_phone);
end;
$$;

-- The immutable normalizer is also evaluated by the expression index on customer writes.
-- Authenticated users need EXECUTE for inserts/updates that maintain that index.
grant execute on function public.mixone_normalize_phone(text) to authenticated;

revoke all on function public.mixone_sync_verified_customer_phone() from public, anon;
grant execute on function public.mixone_sync_verified_customer_phone() to authenticated;
