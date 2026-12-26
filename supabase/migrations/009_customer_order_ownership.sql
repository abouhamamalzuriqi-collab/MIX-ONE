-- MIX ONE: bind orders to the authenticated customer and allow customers
-- to read only their own order history and order lines.

alter table public.orders
  add column if not exists customer_id uuid
  references public.profiles(id) on delete set null;

-- Keep the customer moderation flag available on clean schema installations.
alter table public.profiles
  add column if not exists is_blocked boolean not null default false;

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
do $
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
$;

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
