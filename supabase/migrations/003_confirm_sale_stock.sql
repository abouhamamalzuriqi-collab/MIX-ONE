-- MIX ONE: deduct inventory only when an admin confirms a sale.
alter table public.orders
  add column if not exists stock_deducted_at timestamptz;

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

    update public.products
    set stock_quantity = stock_quantity - v_item.quantity
    where id = v_item.product_id
      and stock_quantity >= v_item.quantity;

    get diagnostics v_rows = row_count;
    if v_rows <> 1 then
      raise exception 'المخزون غير كافٍ للمنتج: %', v_item.product_name;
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
