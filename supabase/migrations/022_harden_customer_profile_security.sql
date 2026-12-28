-- MIX ONE: harden profile-related SECURITY DEFINER routines.
-- Customer phone identity may only change through the verified Auth OTP flow;
-- profile editing may update descriptive fields but never change the phone.

-- Shared timestamp trigger: pin name resolution and keep it trigger-only.
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := pg_catalog.now();
  return new;
end;
$$;

revoke all on function public.set_updated_at() from public, anon, authenticated;


create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles
    (id, email, display_name, phone, city, location, governorate, district, address, gender, avatar_url)
  values
    (
      new.id,
      coalesce(new.email, nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'contact_email'), '')),
      coalesce(
        nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'display_name'), ''),
        nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'full_name'), ''),
        nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'name'), ''),
        ''
      ),
      -- Temporary password-based onboarding: retain the submitted phone on
      -- initial profile creation even before ownership verification. The
      -- phone-change trigger still prevents changing it later without OTP.
      coalesce(
        nullif(pg_catalog.btrim(new.phone), ''),
        nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'phone'), '')
      ),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'city'), ''),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'location'), ''),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'governorate'), ''),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'district'), ''),
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'address'), ''),
      case when new.raw_user_meta_data ->> 'gender' in ('male','female')
           then new.raw_user_meta_data ->> 'gender' else null end,
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'avatar_url'), '')
    )
  on conflict (id) do update
    set email = excluded.email,
        phone = coalesce(excluded.phone, public.profiles.phone);
  return new;
end;
$$;

create or replace function public.mixone_update_my_profile_v2(
  p_display_name text,
  p_phone text,
  p_city text,
  p_location text,
  p_governorate text,
  p_district text,
  p_address text,
  p_gender text,
  p_avatar_url text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_is_blocked boolean;
  v_current_phone text;
  v_avatar_url text := nullif(pg_catalog.btrim(p_avatar_url), '');
begin
  if v_user_id is null then
    raise exception 'يجب تسجيل الدخول لتحديث الملف الشخصي';
  end if;

  select p.role, p.is_blocked, p.phone
    into v_role, v_is_blocked, v_current_phone
  from public.profiles p
  where p.id = v_user_id
  for update;

  if not found or v_role <> 'customer' then
    raise exception 'الحساب غير مصرح له بتحديث ملف العميل';
  end if;
  if coalesce(v_is_blocked, false) then
    raise exception 'هذا الحساب موقوف عن تعديل بياناته';
  end if;

  if public.mixone_normalize_phone(nullif(pg_catalog.btrim(p_phone), ''))
     is distinct from public.mixone_normalize_phone(v_current_phone) then
    raise exception 'لا يمكن تغيير رقم الهاتف من الملف الشخصي؛ استخدم مسار التحقق برمز الهاتف';
  end if;

  if nullif(pg_catalog.btrim(p_display_name), '') is null then
    raise exception 'اسم العميل مطلوب';
  end if;
  if p_gender is not null and p_gender not in ('male','female') then
    raise exception 'يرجى اختيار النوع بشكل صحيح';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_display_name)) > 100
     or pg_catalog.length(coalesce(p_phone, '')) > 30
     or pg_catalog.length(coalesce(p_city, '')) > 100
     or pg_catalog.length(coalesce(p_location, '')) > 300
     or pg_catalog.length(coalesce(p_governorate, '')) > 100
     or pg_catalog.length(coalesce(p_district, '')) > 100
     or pg_catalog.length(coalesce(p_address, '')) > 500 then
    raise exception 'تجاوز أحد حقول الملف الشخصي الحد المسموح';
  end if;
  if v_avatar_url is not null and v_avatar_url !~* '^https?://' then
    raise exception 'رابط الصورة يجب أن يبدأ بـ http:// أو https://';
  end if;

  update public.profiles
  set display_name = pg_catalog.btrim(p_display_name),
      city = nullif(pg_catalog.btrim(p_city), ''),
      location = nullif(pg_catalog.btrim(p_location), ''),
      governorate = nullif(pg_catalog.btrim(p_governorate), ''),
      district = nullif(pg_catalog.btrim(p_district), ''),
      address = nullif(pg_catalog.btrim(p_address), ''),
      gender = p_gender,
      avatar_url = v_avatar_url
  where id = v_user_id;
end;
$$;

revoke all on function public.mixone_update_my_profile_v2(text,text,text,text,text,text,text,text,text)
  from public, anon;
grant execute on function public.mixone_update_my_profile_v2(text,text,text,text,text,text,text,text,text)
  to authenticated;

-- The storefront now uses the hardened v2 RPC. Retire the older profile RPC,
-- which still accepts a phone argument and does not enforce the current
-- customer moderation checks.
revoke all on function public.mixone_update_my_profile(text,text,text,text,text,text)
  from public, anon, authenticated;

create or replace function public.mixone_validate_customer_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text;
begin
  if auth.uid() is null then
    raise exception 'يجب تسجيل الدخول لإرسال الرسائل';
  end if;
  if nullif(pg_catalog.btrim(new.body), '') is null or pg_catalog.length(new.body) > 4000 then
    raise exception 'نص الرسالة فارغ أو أطول من الحد المسموح';
  end if;

  select p.role into v_role
  from public.profiles p
  where p.id = new.customer_id;

  if not found or v_role <> 'customer' then
    raise exception 'المحادثة لا تخص حساب عميل صالحاً';
  end if;

  new.sender_id := auth.uid();
  if public.is_admin() then
    new.sender_role := 'admin';
  else
    if new.customer_id <> auth.uid() or v_role <> 'customer' then
      raise exception 'لا يمكنك إرسال رسالة في محادثة عميل آخر';
    end if;
    new.sender_role := 'customer';
  end if;
  new.body := pg_catalog.btrim(new.body);
  return new;
end;
$$;

revoke all on function public.mixone_validate_customer_message() from public, anon, authenticated;

-- Trigger functions are invoked by PostgreSQL triggers, not through client RPC.
-- Remove their default API execution grants, including the legacy trigger
-- function retained by older installations when it exists.
revoke all on function public.handle_new_user() from public, anon, authenticated;

do $$
begin
  -- Installations may have either trigger-function name depending on the
  -- earlier order-ownership migration that was applied.
  if pg_catalog.to_regprocedure('public.mixone_set_order_customer()') is not null then
    execute 'revoke all on function public.mixone_set_order_customer() from public, anon, authenticated';
  end if;

  if pg_catalog.to_regprocedure('public.mixone_attach_order_customer()') is not null then
    execute 'revoke all on function public.mixone_attach_order_customer() from public, anon, authenticated';
  end if;
end;
$$;

-- is_admin is used by authenticated RLS policies and admin workflows.
-- It must not be callable by anonymous clients.
revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- Supabase may grant EXECUTE to the anon role through default privileges.
-- Explicitly revoke anonymous execution from administrative order RPCs while
-- preserving authenticated access; each RPC also checks the administrator role.
revoke all on function public.mixone_confirm_order_sale(uuid) from anon;
revoke all on function public.mixone_cancel_order(uuid) from anon;
revoke all on function public.mixone_delete_orders(uuid[]) from anon;
revoke all on function public.mixone_advance_order_status(uuid, text) from anon;
