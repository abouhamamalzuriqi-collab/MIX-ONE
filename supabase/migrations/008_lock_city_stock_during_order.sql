-- MIX ONE migration 008: serialize stock validation for concurrent checkouts.
-- Extends order creation, admin cancellation, and admin deletion safeguards.
-- Existing order records and inventory quantities are not rewritten by this migration.
-- The inventory row lock is held until the transaction commits or rolls back.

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
  v_already_in_order bigint;
  v_city_stock integer;
  v_reserved_quantity bigint := 0;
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

  if v_payment_method <> 'cod' then
    raise exception 'الدفع الإلكتروني غير متاح حالياً';
  end if;

  if coalesce(jsonb_typeof(payload->'items'), '') <> 'array' then
    raise exception 'سلة المشتريات غير صحيحة';
  end if;

  if jsonb_array_length(payload->'items') = 0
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

  for v_item in
    select value from jsonb_array_elements(payload->'items')
    order by value->>'product_id'
  loop
    v_count := v_count + 1;
    begin
      v_quantity := (v_item->>'quantity')::integer;
    exception when others then
      raise exception 'كمية المنتج غير صحيحة';
    end;

    if v_quantity is null or v_quantity < 1 or v_quantity > 100 then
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

    select coalesce(sum(oi.quantity), 0)
      into v_already_in_order
    from public.order_items oi
    where oi.order_id = v_order_id and oi.product_id = v_product.id;

    -- Lock the city-inventory row so concurrent checkouts cannot both
    -- validate against the same available quantity.
    select i.quantity into v_city_stock
    from public.product_city_inventory i
    where i.product_id = v_product.id and i.city_id = v_city_id
    for update;

    if not found then
      raise exception 'المنتج % غير متوفر في المدينة المختارة', v_product.name;
    end if;

    -- Count quantities held by other active orders that have not yet had
    -- their stock deducted. The row lock above serializes this check.
    select coalesce(sum(oi.quantity), 0)
      into v_reserved_quantity
    from public.order_items oi
    join public.orders o on o.id = oi.order_id
    where oi.product_id = v_product.id
      and o.city_id = v_city_id
      and o.id <> v_order_id
      and o.stock_deducted_at is null
      and coalesce(o.order_status, '') <> 'cancelled'
      and coalesce(o.payment_status, '') not in ('failed', 'refunded');

    if v_city_stock < v_reserved_quantity + v_already_in_order + v_quantity then
      raise exception 'الكمية المطلوبة من المنتج % تتجاوز المخزون المتاح بعد احتساب الطلبات المعلقة', v_product.name;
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

revoke all on function public.mixone_create_order(jsonb) from public, anon;
grant execute on function public.mixone_create_order(jsonb) to authenticated;


-- Do not allow a pending/failed/refunded online payment to consume inventory.
-- Keep sale deduction idempotent and ordered by product ID.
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

  if v_order.payment_status in ('failed', 'refunded') then
    raise exception 'لا يمكن تأكيد بيع طلب فشل دفعه أو تم استرداده';
  end if;

  if v_order.payment_method = 'online' and coalesce(v_order.payment_status, '') <> 'paid' then
    raise exception 'لا يمكن تأكيد بيع طلب الدفع الإلكتروني قبل تأكيد السداد';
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

revoke all on function public.mixone_confirm_order_sale(uuid) from public;
grant execute on function public.mixone_confirm_order_sale(uuid) to authenticated;



-- Admin cancellation releases the order's reserved quantity because cancelled
-- orders are excluded from the reservation calculation above.
create or replace function public.mixone_cancel_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order public.orders%rowtype;
begin
  if not public.is_admin() then
    raise exception 'غير مصرح: إلغاء الطلبات متاح للمدير فقط';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'الطلب غير موجود';
  end if;

  if v_order.stock_deducted_at is not null then
    raise exception 'لا يمكن إلغاء طلب تم تأكيد بيعه وخصم مخزونه';
  end if;

  if v_order.payment_status = 'paid' then
    raise exception 'لا يمكن إلغاء طلب مدفوع قبل معالجة الاسترداد';
  end if;

  if v_order.order_status in ('shipped', 'delivered') then
    raise exception 'لا يمكن إلغاء طلب تم شحنه أو تسليمه';
  end if;

  if v_order.order_status = 'cancelled' then
    return jsonb_build_object('success', true, 'already_cancelled', true);
  end if;

  update public.orders
  set order_status = 'cancelled'
  where id = p_order_id;

  return jsonb_build_object('success', true, 'already_cancelled', false);
end;
$$;

revoke all on function public.mixone_cancel_order(uuid) from public;
grant execute on function public.mixone_cancel_order(uuid) to authenticated;


-- Preserve inventory and audit history: orders with deducted stock cannot be
-- hard-deleted through the admin bulk-delete RPC.
create or replace function public.mixone_delete_orders(p_order_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_deleted integer;
begin
  if not public.is_admin() then
    raise exception 'غير مصرح: حذف الطلبات متاح للمدير فقط';
  end if;

  if p_order_ids is null or cardinality(p_order_ids) = 0 then
    raise exception 'حدد طلباً واحداً على الأقل للحذف';
  end if;

  perform 1
  from public.orders
  where id = any(p_order_ids)
  order by id
  for update;

  if exists (
    select 1
    from public.orders
    where id = any(p_order_ids)
      and (
        stock_deducted_at is not null
        or payment_status in ('paid', 'refunded')
        or order_status in ('shipped', 'delivered')
      )
  ) then
    raise exception 'لا يمكن حذف طلب مدفوع أو تم شحنه أو تسليمه أو خصم مخزونه؛ احتفظ بسجل الطلب';
  end if;

  delete from public.orders
  where id = any(p_order_ids)
    and stock_deducted_at is null
    and coalesce(payment_status, '') not in ('paid', 'refunded')
    and coalesce(order_status, '') not in ('shipped', 'delivered');

  get diagnostics v_deleted = row_count;

  return jsonb_build_object('success', true, 'deleted_count', v_deleted);
end;
$$;

revoke all on function public.mixone_delete_orders(uuid[]) from public;
grant execute on function public.mixone_delete_orders(uuid[]) to authenticated;


-- Support the reservation aggregate efficiently as the order history grows.
-- The first index finds matching product lines and covers the summed quantity.
create index if not exists order_items_product_order_reservation_idx
  on public.order_items(product_id, order_id) include (quantity)
  where product_id is not null;

-- Restrict reservation scans to orders that can still hold stock in a city.
create index if not exists orders_city_active_reservation_idx
  on public.orders(city_id, id)
  where stock_deducted_at is null
    and coalesce(order_status, '') <> 'cancelled'
    and coalesce(payment_status, '') not in ('failed', 'refunded');
