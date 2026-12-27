-- MIX ONE: prevent admin inventory edits from consuming quantities
-- already reserved by active orders. The inventory row lock serializes this
-- guard with the checkout RPC, which also locks the same row.

create or replace function public.mixone_guard_city_inventory_reservations()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_reserved_quantity bigint := 0;
begin
  -- A row cannot be removed while active orders still depend on its stock.
  if tg_op = 'DELETE' then
    if old.city_id is null then
      return old;
    end if;
  else
    if new.city_id is null then
      return new;
    end if;
  end if;

  select coalesce(sum(oi.quantity), 0)::bigint
    into v_reserved_quantity
  from public.order_items oi
  join public.orders o on o.id = oi.order_id
  where oi.product_id = case when tg_op = 'DELETE' then old.product_id else new.product_id end
    and o.city_id = case when tg_op = 'DELETE' then old.city_id else new.city_id end
    and o.stock_deducted_at is null
    and coalesce(o.order_status, '') <> 'cancelled'
    and coalesce(o.payment_status, '') not in ('failed', 'refunded');

  -- Moving an inventory row must not detach reservations from its old city/product.
  if tg_op = 'UPDATE'
     and (old.product_id is distinct from new.product_id
          or old.city_id is distinct from new.city_id) then
    select coalesce(sum(oi.quantity), 0)::bigint
      into v_reserved_quantity
    from public.order_items oi
    join public.orders o on o.id = oi.order_id
    where oi.product_id = old.product_id
      and o.city_id = old.city_id
      and o.stock_deducted_at is null
      and coalesce(o.order_status, '') <> 'cancelled'
      and coalesce(o.payment_status, '') not in ('failed', 'refunded');

    if v_reserved_quantity > 0 then
      raise exception
        'لا يمكن نقل سجل المخزون؛ توجد % قطعة محجوزة في المدينة والمنتج الحاليين',
        v_reserved_quantity
        using errcode = '23514';
    end if;

    v_reserved_quantity := 0;
    select coalesce(sum(oi.quantity), 0)::bigint
      into v_reserved_quantity
    from public.order_items oi
    join public.orders o on o.id = oi.order_id
    where oi.product_id = new.product_id
      and o.city_id = new.city_id
      and o.stock_deducted_at is null
      and coalesce(o.order_status, '') <> 'cancelled'
      and coalesce(o.payment_status, '') not in ('failed', 'refunded');
  end if;

  if v_reserved_quantity > 0 and tg_op = 'DELETE' then
    raise exception
      'لا يمكن حذف سجل المخزون؛ توجد % قطعة محجوزة في طلبات نشطة',
      v_reserved_quantity
      using errcode = '23514';
  end if;

  if tg_op <> 'DELETE' and new.quantity < v_reserved_quantity then
    raise exception
      'لا يمكن خفض مخزون المدينة إلى %؛ توجد % قطعة محجوزة في طلبات نشطة',
      new.quantity, v_reserved_quantity
      using errcode = '23514';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

drop trigger if exists mixone_guard_city_inventory_reservations_trigger
  on public.product_city_inventory;

create trigger mixone_guard_city_inventory_reservations_trigger
before insert or update of quantity, product_id, city_id
on public.product_city_inventory
for each row
execute function public.mixone_guard_city_inventory_reservations();

drop trigger if exists mixone_prevent_delete_reserved_city_inventory_trigger
  on public.product_city_inventory;

create trigger mixone_prevent_delete_reserved_city_inventory_trigger
before delete on public.product_city_inventory
for each row
execute function public.mixone_guard_city_inventory_reservations();


-- Mark the order as deducted inside the same transaction before changing
-- inventory. The reservation guard then excludes this order while preserving
-- all other active reservations. Any failure rolls the marker back as well.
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

  -- This update is transactional: it is rolled back if any deduction fails.
  update public.orders
  set stock_deducted_at = now()
  where id = p_order_id;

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
  set order_status = case when order_status = 'new' then 'confirmed' else order_status end
  where id = p_order_id;

  return jsonb_build_object('success', true, 'already_deducted', false);
end;
$$;

revoke all on function public.mixone_guard_city_inventory_reservations() from public;
revoke all on function public.mixone_confirm_order_sale(uuid) from public;
grant execute on function public.mixone_confirm_order_sale(uuid) to authenticated;
