-- MIX ONE: attach new orders to a selected city and deduct sales from that city's inventory.
-- Legacy orders with city_id IS NULL continue using the original global stock behavior.

alter table public.orders
  add column if not exists city_id uuid references public.cities(id) on delete restrict;

create index if not exists orders_city_created_idx
  on public.orders(city_id, created_at desc);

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
  v_city_id uuid;
  v_subtotal bigint := 0;
  v_delivery_fee bigint := 0;
  v_item jsonb;
  v_product public.products%rowtype;
  v_quantity integer;
  v_count integer := 0;
  v_already_in_order integer;
  v_city_stock integer;
begin
  v_customer_name := nullif(trim(payload->>'customer_name'), '');
  v_phone := nullif(trim(payload->>'phone'), '');
  v_governorate := nullif(trim(payload->>'governorate'), '');
  v_district := nullif(trim(payload->>'district'), '');
  v_address := nullif(trim(payload->>'address'), '');
  v_notes := coalesce(payload->>'notes', '');
  v_payment_method := coalesce(payload->>'payment_method', 'cod');

  begin
    v_city_id := nullif(payload->>'city_id', '')::uuid;
  exception when others then
    raise exception 'المدينة المختارة غير صحيحة';
  end;

  if v_customer_name is null or v_phone is null or v_governorate is null
     or v_district is null or v_address is null then
    raise exception 'يرجى إكمال بيانات العميل والعنوان';
  end if;

  if v_city_id is null then
    raise exception 'يرجى اختيار المدينة قبل إرسال الطلب';
  end if;

  if not exists (
    select 1 from public.cities c
    where c.id = v_city_id and c.is_active = true
  ) then
    raise exception 'المدينة المختارة غير متاحة حالياً';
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
    customer_name, phone, governorate, district, address, notes, city_id,
    payment_method, payment_status, order_status,
    subtotal_yer, delivery_fee_yer, total_yer
  ) values (
    v_customer_name, v_phone, v_governorate, v_district, v_address, v_notes, v_city_id,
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

    begin
      select * into v_product
      from public.products
      where id = (v_item->>'product_id')::uuid
        and is_active = true
      for share;
    exception when invalid_text_representation then
      raise exception 'أحد المنتجات غير صحيح';
    end;

    if not found then
      raise exception 'أحد المنتجات لم يعد متاحاً';
    end if;

    select coalesce(sum(oi.quantity), 0)::integer
      into v_already_in_order
    from public.order_items oi
    where oi.order_id = v_order_id and oi.product_id = v_product.id;

    select i.quantity into v_city_stock
    from public.product_city_inventory i
    where i.product_id = v_product.id and i.city_id = v_city_id;

    if not found then
      raise exception 'المنتج % غير متوفر في المدينة المختارة', v_product.name;
    end if;

    if v_city_stock < v_already_in_order + v_quantity then
      raise exception 'الكمية المطلوبة من المنتج % أكبر من مخزون المدينة', v_product.name;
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
end;
$$;

create or replace function public.mixone_confirm_order_sale(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order public.orders%rowtype;
  v_item record;
  v_rows integer;
begin
  if not public.is_admin() then
    raise exception 'غير مصرح: هذه العملية للمدير فقط';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'الطلب غير موجود';
  end if;

  if v_order.stock_deducted_at is not null then
    return jsonb_build_object('success', true, 'already_deducted', true);
  end if;

  if v_order.order_status = 'cancelled' then
    raise exception 'لا يمكن تأكيد بيع طلب ملغي';
  end if;

  for v_item in
    select product_id, product_name, quantity
    from public.order_items
    where order_id = p_order_id
    order by product_id
  loop
    if v_item.product_id is null then
      raise exception 'المنتج % لم يعد موجوداً في سجل المنتجات', v_item.product_name;
    end if;

    if v_order.city_id is null then
      -- Keep existing pending orders, created before city selection, compatible.
      update public.products
      set stock_quantity = stock_quantity - v_item.quantity
      where id = v_item.product_id
        and stock_quantity >= v_item.quantity;
    else
      update public.product_city_inventory
      set quantity = quantity - v_item.quantity
      where product_id = v_item.product_id
        and city_id = v_order.city_id
        and quantity >= v_item.quantity;
    end if;

    get diagnostics v_rows = row_count;
    if v_rows <> 1 then
      raise exception 'المخزون غير كافٍ للمنتج % في مدينة الطلب', v_item.product_name;
    end if;
  end loop;

  update public.orders
  set stock_deducted_at = now(),
      order_status = case when order_status = 'new' then 'confirmed' else order_status end
  where id = p_order_id;

  return jsonb_build_object('success', true, 'already_deducted', false);
end;
$$;

revoke all on function public.mixone_create_order(jsonb) from public;
grant execute on function public.mixone_create_order(jsonb) to anon, authenticated;

revoke all on function public.mixone_confirm_order_sale(uuid) from public;
grant execute on function public.mixone_confirm_order_sale(uuid) to authenticated;
