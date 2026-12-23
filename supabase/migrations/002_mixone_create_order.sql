-- MIX ONE: secure order creation endpoint for the public storefront.
-- Run this once in Supabase SQL Editor after schema.sql.

create or replace function public.mixone_create_order(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order_id uuid;
  v_order_number bigint;
  v_customer_name text;
  v_phone text;
  v_governorate text;
  v_district text;
  v_address text;
  v_notes text;
  v_payment_method text;
  v_subtotal bigint := 0;
  v_delivery_fee bigint := 0;
  v_item jsonb;
  v_product public.products%rowtype;
  v_quantity integer;
  v_count integer := 0;
begin
  v_customer_name := nullif(trim(payload->>'customer_name'), '');
  v_phone := nullif(trim(payload->>'phone'), '');
  v_governorate := nullif(trim(payload->>'governorate'), '');
  v_district := nullif(trim(payload->>'district'), '');
  v_address := nullif(trim(payload->>'address'), '');
  v_notes := coalesce(payload->>'notes', '');
  v_payment_method := coalesce(payload->>'payment_method', 'cod');

  if v_customer_name is null or v_phone is null or v_governorate is null
     or v_district is null or v_address is null then
    raise exception 'يرجى إكمال بيانات العميل والعنوان';
  end if;

  if v_payment_method not in ('cod', 'online') then
    raise exception 'طريقة الدفع غير صحيحة';
  end if;

  if jsonb_typeof(payload->'items') <> 'array'
     or jsonb_array_length(payload->'items') = 0
     or jsonb_array_length(payload->'items') > 50 then
    raise exception 'سلة المشتريات غير صحيحة';
  end if;

  insert into public.orders (
    customer_name, phone, governorate, district, address, notes,
    payment_method, payment_status, order_status,
    subtotal_yer, delivery_fee_yer, total_yer
  ) values (
    v_customer_name, v_phone, v_governorate, v_district, v_address, v_notes,
    v_payment_method, 'pending', 'new', 0, 0, 0
  )
  returning id, order_number into v_order_id, v_order_number;

  for v_item in select value from jsonb_array_elements(payload->'items')
  loop
    v_count := v_count + 1;
    begin
      v_quantity := (v_item->>'quantity')::integer;
    exception when others then
      raise exception 'كمية المنتج غير صحيحة';
    end;

    if v_quantity < 1 or v_quantity > 100 then
      raise exception 'كمية المنتج غير صحيحة';
    end if;

    select * into v_product
    from public.products
    where id = (v_item->>'product_id')::uuid
      and is_active = true
    for share;

    if not found then
      raise exception 'أحد المنتجات لم يعد متاحاً';
    end if;

    v_subtotal := v_subtotal + (v_product.price_yer * v_quantity);

    insert into public.order_items (
      order_id, product_id, product_name, unit_price_yer, quantity, line_total_yer
    ) values (
      v_order_id, v_product.id, v_product.name, v_product.price_yer,
      v_quantity, v_product.price_yer * v_quantity
    );
  end loop;

  update public.orders
  set subtotal_yer = v_subtotal,
      delivery_fee_yer = v_delivery_fee,
      total_yer = v_subtotal + v_delivery_fee
  where id = v_order_id;

  return jsonb_build_object(
    'id', v_order_id,
    'order_number', v_order_number,
    'total_yer', v_subtotal + v_delivery_fee
  );
exception
  when others then
    raise;
end;
$$;

revoke all on function public.mixone_create_order(jsonb) from public;
grant execute on function public.mixone_create_order(jsonb) to anon, authenticated;

-- Admins can review and update orders only after signing in with an admin profile.
drop policy if exists "admin manage orders" on public.orders;
create policy "admin manage orders" on public.orders
for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "admin manage order items" on public.order_items;
create policy "admin manage order items" on public.order_items
for all to authenticated
using (public.is_admin())
with check (public.is_admin());
