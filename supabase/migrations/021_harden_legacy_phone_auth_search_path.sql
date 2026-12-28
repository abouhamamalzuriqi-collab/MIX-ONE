-- MIX ONE: harden legacy phone identity routines without breaking name resolution.
-- Use an empty search_path and explicitly qualify auth/public/catalog references.

create or replace function public.mixone_normalize_phone(p_phone text)
returns text
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  v text := pg_catalog.regexp_replace(p_phone, '[^0-9]', '', 'g');
begin
  if v like '00967%' then
    v := pg_catalog.substr(v, 3);
  elsif v like '0%' and pg_catalog.length(v) = 10 then
    v := '967' || pg_catalog.substr(v, 2);
  elsif pg_catalog.length(v) = 9 and v like '7%' then
    v := '967' || v;
  end if;
  return v;
end;
$$;

create or replace function public.mixone_guard_customer_phone_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.role = 'customer' and new.phone is distinct from old.phone then
    if auth.uid() is distinct from old.id or not exists (
      select 1
      from auth.users u
      where u.id = old.id
        and u.phone_confirmed_at is not null
        and public.mixone_normalize_phone(u.phone) = public.mixone_normalize_phone(new.phone)
    ) then
      raise exception 'لا يمكن تغيير رقم الهاتف إلا بعد تأكيده من خلال رمز التحقق';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.mixone_sync_verified_customer_phone()
returns jsonb
language plpgsql
security definer
set search_path = ''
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

  if exists (
    select 1
    from public.profiles p
    where p.id <> v_user_id
      and p.role = 'customer'
      and p.phone is not null
      and public.mixone_normalize_phone(p.phone) = public.mixone_normalize_phone(v_phone)
  ) then
    raise exception 'رقم الهاتف مرتبط بملف عميل آخر. تواصل مع الإدارة لربط الحسابين بأمان';
  end if;

  update public.profiles
  set phone = v_phone
  where id = v_user_id;

  return pg_catalog.jsonb_build_object('verified', true, 'phone', v_phone);
end;
$$;

revoke all on function public.mixone_sync_verified_customer_phone() from public, anon;
grant execute on function public.mixone_sync_verified_customer_phone() to authenticated;

create or replace function public.mixone_claim_legacy_orders_by_phone()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_phone text;
  v_profile_phone text;
  v_role text;
  v_claimed integer := 0;
begin
  if v_user_id is null then
    raise exception 'يجب تسجيل الدخول أولاً';
  end if;

  select u.phone, p.phone, p.role
    into v_phone, v_profile_phone, v_role
  from auth.users u
  join public.profiles p on p.id = u.id
  where u.id = v_user_id
    and u.phone_confirmed_at is not null
  for update of p;

  if not found or v_role <> 'customer' or v_phone is null
     or public.mixone_normalize_phone(v_phone) is distinct from public.mixone_normalize_phone(v_profile_phone) then
    raise exception 'يجب تأكيد رقم الهاتف وربطه بملف العميل قبل استعادة الطلبات السابقة';
  end if;

  update public.orders o
  set customer_id = v_user_id
  where o.customer_id is null
    and public.mixone_normalize_phone(o.phone) = public.mixone_normalize_phone(v_phone);

  get diagnostics v_claimed = row_count;
  return pg_catalog.jsonb_build_object('claimed_orders', v_claimed);
end;
$$;

revoke all on function public.mixone_claim_legacy_orders_by_phone() from public, anon;
grant execute on function public.mixone_claim_legacy_orders_by_phone() to authenticated;

-- Preserve the trigger's intended availability after replacing its function.
revoke all on function public.mixone_guard_customer_phone_change() from public, anon, authenticated;
