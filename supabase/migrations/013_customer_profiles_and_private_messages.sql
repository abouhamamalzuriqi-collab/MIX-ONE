-- MIX ONE: extended customer profiles and private customer-manager messaging.
-- Apply this migration in Supabase SQL Editor before using the new UI.

alter table public.profiles
  add column if not exists email text,
  add column if not exists gender text,
  add column if not exists city text,
  add column if not exists location text;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'profiles_gender_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_gender_check
      check (gender is null or gender in ('male','female'));
  end if;
end;
$$;

update public.profiles p
set email = u.email
from auth.users u
where u.id = p.id and (p.email is null or p.email = '');

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
begin
  insert into public.profiles
    (id, email, display_name, phone, city, location, governorate, district, address, gender, avatar_url)
  values
    (
      new.id,
      new.email,
      coalesce(new.raw_user_meta_data ->> 'display_name', ''),
      nullif(trim(new.raw_user_meta_data ->> 'phone'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'city'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'location'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'governorate'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'district'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'address'), ''),
      case when new.raw_user_meta_data ->> 'gender' in ('male','female')
           then new.raw_user_meta_data ->> 'gender' else null end,
      nullif(trim(new.raw_user_meta_data ->> 'avatar_url'), '')
    )
  on conflict (id) do update
    set email = excluded.email;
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
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_is_blocked boolean;
  v_avatar_url text := nullif(trim(p_avatar_url), '');
begin
  if v_user_id is null then
    raise exception 'يجب تسجيل الدخول لتحديث الملف الشخصي';
  end if;

  select role, is_blocked into v_role, v_is_blocked
  from public.profiles where id = v_user_id for update;

  if not found or v_role <> 'customer' then
    raise exception 'الحساب غير مصرح له بتحديث ملف العميل';
  end if;
  if coalesce(v_is_blocked, false) then
    raise exception 'هذا الحساب موقوف عن تعديل بياناته';
  end if;
  if nullif(trim(p_display_name), '') is null then
    raise exception 'اسم العميل مطلوب';
  end if;
  if p_gender is not null and p_gender not in ('male','female') then
    raise exception 'يرجى اختيار النوع بشكل صحيح';
  end if;
  if length(trim(p_display_name)) > 100
     or length(coalesce(p_phone, '')) > 30
     or length(coalesce(p_city, '')) > 100
     or length(coalesce(p_location, '')) > 300
     or length(coalesce(p_governorate, '')) > 100
     or length(coalesce(p_district, '')) > 100
     or length(coalesce(p_address, '')) > 500 then
    raise exception 'تجاوز أحد حقول الملف الشخصي الحد المسموح';
  end if;
  if v_avatar_url is not null and v_avatar_url !~* '^https?://' then
    raise exception 'رابط الصورة يجب أن يبدأ بـ http:// أو https://';
  end if;

  update public.profiles
  set display_name = trim(p_display_name),
      phone = nullif(trim(p_phone), ''),
      city = nullif(trim(p_city), ''),
      location = nullif(trim(p_location), ''),
      governorate = nullif(trim(p_governorate), ''),
      district = nullif(trim(p_district), ''),
      address = nullif(trim(p_address), ''),
      gender = p_gender,
      avatar_url = v_avatar_url
  where id = v_user_id;
end;
$$;

revoke all on function public.mixone_update_my_profile_v2(text,text,text,text,text,text,text,text,text) from public;
grant execute on function public.mixone_update_my_profile_v2(text,text,text,text,text,text,text,text,text) to authenticated;

create table if not exists public.customer_messages (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  sender_role text not null check (sender_role in ('customer','admin')),
  body text not null check (length(trim(body)) between 1 and 4000),
  created_at timestamptz not null default now()
);

create index if not exists customer_messages_thread_idx
  on public.customer_messages(customer_id, created_at asc);

alter table public.customer_messages enable row level security;

drop policy if exists "customer messages read own or admin" on public.customer_messages;
create policy "customer messages read own or admin"
  on public.customer_messages for select to authenticated
  using (customer_id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists "customer messages insert own or admin" on public.customer_messages;
create policy "customer messages insert own or admin"
  on public.customer_messages for insert to authenticated
  with check (
    (customer_id = (select auth.uid()) and sender_id = (select auth.uid()) and sender_role = 'customer')
    or
    ((select public.is_admin()) and sender_id = (select auth.uid()) and sender_role = 'admin')
  );

create or replace function public.mixone_validate_customer_message()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_role text;
begin
  if auth.uid() is null then
    raise exception 'يجب تسجيل الدخول لإرسال الرسائل';
  end if;
  if nullif(trim(new.body), '') is null or length(new.body) > 4000 then
    raise exception 'نص الرسالة فارغ أو أطول من الحد المسموح';
  end if;

  select role into v_role from public.profiles
  where id = new.customer_id;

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
  new.body := trim(new.body);
  return new;
end;
$$;

drop trigger if exists mixone_validate_customer_message_trigger on public.customer_messages;
create trigger mixone_validate_customer_message_trigger
before insert on public.customer_messages
for each row execute function public.mixone_validate_customer_message();

revoke all on function public.mixone_validate_customer_message() from public;
