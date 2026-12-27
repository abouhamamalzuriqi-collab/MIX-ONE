-- MIX ONE: passwordless phone identity, verified phone sync, and safe legacy-order claiming.
-- Apply after migration 014_customer_account_recovery.sql.

create or replace function public.mixone_normalize_phone(p_phone text)
returns text
language plpgsql
immutable
strict
set search_path = public, pg_temp
as $$
declare
  v text := regexp_replace(p_phone, '[^0-9]', '', 'g');
begin
  if v like '00967%' then
    v := substr(v, 3);
  elsif v like '0%' and length(v) = 10 then
    v := '967' || substr(v, 2);
  elsif length(v) = 9 and v like '7%' then
    v := '967' || v;
  end if;
  return v;
end;
$$;

revoke all on function public.mixone_normalize_phone(text) from public, anon, authenticated;

-- A customer phone may only be changed after Supabase Auth has confirmed
-- the same phone on the currently authenticated customer identity.
create or replace function public.mixone_guard_customer_phone_change()
returns trigger
language plpgsql
security definer
set search_path = public, auth, pg_temp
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

-- Called after a successful SMS/WhatsApp OTP verification. The same RPC works
-- regardless of the delivery channel; the channel is selected in the client.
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

  return jsonb_build_object('verified', true, 'phone', v_phone);
end;
$$;

revoke all on function public.mixone_sync_verified_customer_phone() from public, anon;
grant execute on function public.mixone_sync_verified_customer_phone() to authenticated;

-- Legacy orders were deliberately left unassigned by migration 009.
-- Once a customer proves control of the phone attached to their account,
-- attach only unowned orders whose stored phone matches that verified number.
create or replace function public.mixone_claim_legacy_orders_by_phone()
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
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
  return jsonb_build_object('claimed_orders', v_claimed);
end;
$$;

revoke all on function public.mixone_claim_legacy_orders_by_phone() from public, anon;
grant execute on function public.mixone_claim_legacy_orders_by_phone() to authenticated;
