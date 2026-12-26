-- MIX ONE: bind orders to the authenticated customer and allow customers
-- to read only their own order history and order lines.
-- Legacy orders are intentionally not linked by phone number: without a
-- verified identity match, automatic backfill could expose another customer's data.

alter table public.orders
  add column if not exists customer_id uuid
  references public.profiles(id) on delete set null;

-- Keep the customer moderation flag available on clean schema installations.
alter table public.profiles
  add column if not exists is_blocked boolean not null default false;

-- Customer profile fields consumed by the storefront account screen.
alter table public.profiles
  add column if not exists phone text,
  add column if not exists governorate text,
  add column if not exists district text,
  add column if not exists address text,
  add column if not exists avatar_url text,
  add column if not exists block_reason text;

-- If customer_id existed before this migration, ensure its profile relationship
-- is still enforced without creating a duplicate foreign key.
do $$
begin
  if not exists (
    select 1
    from pg_constraint c
    where c.conrelid = 'public.orders'::regclass
      and c.confrelid = 'public.profiles'::regclass
      and c.contype = 'f'
      and c.conkey = array[
        (select a.attnum
         from pg_attribute a
         where a.attrelid = 'public.orders'::regclass
           and a.attname = 'customer_id'
           and not a.attisdropped)
      ]::smallint[]
  ) then
    alter table public.orders
      add constraint orders_customer_id_profiles_fkey
      foreign key (customer_id) references public.profiles(id)
      on delete set null;
  end if;
end;
$$;

create index if not exists orders_customer_created_idx
  on public.orders(customer_id, created_at desc)
  where customer_id is not null;

create index if not exists order_items_order_product_idx
  on public.order_items(order_id, product_id);

create or replace function public.mixone_set_order_customer()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_role text;
  v_is_blocked boolean;
  v_user_id uuid;
begin
  -- Never accept a customer identity supplied in the request payload.
  -- The authenticated Supabase JWT is the only source of ownership.
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'يجب تسجيل الدخول بحساب عميل لإرسال الطلب';
  end if;

  select p.role, p.is_blocked
    into v_role, v_is_blocked
  from public.profiles p
  where p.id = v_user_id;

  if not found or v_role <> 'customer' then
    raise exception 'الحساب غير مصرح له بإنشاء طلبات العملاء';
  end if;

  if coalesce(v_is_blocked, false) then
    raise exception 'هذا الحساب موقوف عن إرسال الطلبات';
  end if;

  new.customer_id := v_user_id;
  return new;
end;
$$;

-- Reuse the verified live ownership trigger when it exists. On a clean
-- installation, create the equivalent trigger defined in this migration.
do $$
begin
  if not exists (
    select 1
    from pg_trigger
    where tgrelid = 'public.orders'::regclass
      and tgname = 'mixone_attach_order_customer_trigger'
      and not tgisinternal
  ) then
    drop trigger if exists mixone_validate_order_customer_trigger on public.orders;
    create trigger mixone_validate_order_customer_trigger
    before insert on public.orders
    for each row execute function public.mixone_set_order_customer();
  end if;
end;
$$;

drop policy if exists "customers read own orders" on public.orders;
create policy "customers read own orders"
  on public.orders
  for select
  to authenticated
  using (customer_id = (select auth.uid()));

drop policy if exists "customers read own order items" on public.order_items;
create policy "customers read own order items"
  on public.order_items
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.orders o
      where o.id = order_items.order_id
        and o.customer_id = (select auth.uid())
    )
  );


-- Customers may update only their own contact/profile fields. Role, moderation
-- flags, and moderation reasons are deliberately not accepted as parameters.
create or replace function public.mixone_update_my_profile(
  p_display_name text,
  p_phone text,
  p_governorate text,
  p_district text,
  p_address text,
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

  select role, is_blocked
    into v_role, v_is_blocked
  from public.profiles
  where id = v_user_id
  for update;

  if not found or v_role <> 'customer' then
    raise exception 'الحساب غير مصرح له بتحديث ملف العميل';
  end if;

  if coalesce(v_is_blocked, false) then
    raise exception 'هذا الحساب موقوف عن تعديل بياناته';
  end if;

  if nullif(trim(p_display_name), '') is null then
    raise exception 'اسم العميل مطلوب';
  end if;

  if length(trim(p_display_name)) > 100
     or length(coalesce(p_phone, '')) > 30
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
      governorate = nullif(trim(p_governorate), ''),
      district = nullif(trim(p_district), ''),
      address = nullif(trim(p_address), ''),
      avatar_url = v_avatar_url
  where id = v_user_id;
end;
$$;

revoke all on function public.mixone_update_my_profile(text, text, text, text, text, text) from public;
grant execute on function public.mixone_update_my_profile(text, text, text, text, text, text) to authenticated;


-- Admin-only customer moderation. The target must be a customer; admins cannot
-- change another administrator's status through this function.
create or replace function public.mixone_set_customer_block(
  p_customer_id uuid,
  p_blocked boolean,
  p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_role text;
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'هذه العملية متاحة للمدير فقط';
  end if;

  if p_customer_id is null or p_blocked is null then
    raise exception 'بيانات الإجراء غير مكتملة';
  end if;

  select role into v_role
  from public.profiles
  where id = p_customer_id
  for update;

  if not found or v_role <> 'customer' then
    raise exception 'الحساب المحدد ليس حساب عميل صالحاً';
  end if;

  if p_blocked and nullif(trim(p_reason), '') is null then
    raise exception 'يجب كتابة سبب إيقاف العميل';
  end if;

  if length(coalesce(p_reason, '')) > 500 then
    raise exception 'سبب الإيقاف طويل جداً';
  end if;

  update public.profiles
  set is_blocked = p_blocked,
      block_reason = case when p_blocked then trim(p_reason) else null end
  where id = p_customer_id;
end;
$$;

revoke all on function public.mixone_set_customer_block(uuid, boolean, text) from public;
grant execute on function public.mixone_set_customer_block(uuid, boolean, text) to authenticated;

-- The admin dashboard reads orders and their lines directly through PostgREST.
-- The baseline schema intentionally has no order-table policies, so explicitly
-- grant read access to admins while keeping customer reads owner-scoped.
drop policy if exists "admins read all orders" on public.orders;
create policy "admins read all orders"
  on public.orders
  for select
  to authenticated
  using ((select public.is_admin()));

drop policy if exists "admins read all order items" on public.order_items;
create policy "admins read all order items"
  on public.order_items
  for select
  to authenticated
  using ((select public.is_admin()));

revoke all on function public.mixone_set_order_customer() from public;
grant execute on function public.mixone_set_order_customer() to authenticated;
