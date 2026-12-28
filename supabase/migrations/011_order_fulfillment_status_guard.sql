-- MIX ONE: enforce the order fulfilment lifecycle in the database.
-- Sale confirmation remains the only operation that deducts stock and moves
-- a new order to confirmed. Fulfilment then advances one step at a time.

create or replace function public.mixone_guard_order_status_transition()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.order_status is not distinct from old.order_status then
    return new;
  end if;

  if auth.uid() is null or not public.is_admin() then
    raise exception 'غير مصرح: تغيير حالة الطلب متاح للمدير فقط';
  end if;

  if new.order_status = 'cancelled' then
    if old.order_status not in ('new', 'confirmed', 'preparing')
       or old.stock_deducted_at is not null
       or old.payment_status = 'paid' then
      raise exception 'لا يمكن إلغاء الطلب في حالته الحالية أو بعد الدفع/خصم المخزون';
    end if;
    return new;
  end if;

  if old.order_status = 'new' and new.order_status = 'confirmed' then
    -- Sale confirmation marks stock as deducted before inventory updates so
    -- the reservation trigger excludes this order. At this point OLD may
    -- already carry the marker; only require the new row to retain it.
    if new.stock_deducted_at is null then
      raise exception 'يجب تأكيد البيع وخصم المخزون قبل تأكيد الطلب';
    end if;
  elsif old.order_status = 'confirmed' and new.order_status = 'preparing' then
    if old.stock_deducted_at is null then
      raise exception 'لا يمكن تجهيز طلب لم يُخصم مخزونه';
    end if;
  elsif old.order_status = 'preparing' and new.order_status = 'shipped' then
    if old.stock_deducted_at is null then
      raise exception 'لا يمكن شحن طلب لم يُخصم مخزونه';
    end if;
  elsif old.order_status = 'shipped' and new.order_status = 'delivered' then
    if old.stock_deducted_at is null then
      raise exception 'لا يمكن تسليم طلب لم يُخصم مخزونه';
    end if;
  else
    raise exception 'انتقال حالة الطلب غير مسموح: % إلى %', old.order_status, new.order_status;
  end if;

  return new;
end;
$$;

drop trigger if exists mixone_guard_order_status_transition_trigger on public.orders;
create trigger mixone_guard_order_status_transition_trigger
before update of order_status on public.orders
for each row
execute function public.mixone_guard_order_status_transition();

create or replace function public.mixone_advance_order_status(
  p_order_id uuid,
  p_new_status text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order public.orders%rowtype;
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'غير مصرح: تحديث حالة الطلب متاح للمدير فقط';
  end if;

  if p_order_id is null or p_new_status is null or p_new_status not in ('preparing', 'shipped', 'delivered') then
    raise exception 'بيانات تحديث حالة الطلب غير صحيحة';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'الطلب غير موجود';
  end if;

  if v_order.order_status = p_new_status then
    return jsonb_build_object('success', true, 'unchanged', true);
  end if;

  if v_order.stock_deducted_at is null then
    raise exception 'يجب تأكيد البيع وخصم المخزون أولاً';
  end if;

  if not (
    (v_order.order_status = 'confirmed' and p_new_status = 'preparing')
    or (v_order.order_status = 'preparing' and p_new_status = 'shipped')
    or (v_order.order_status = 'shipped' and p_new_status = 'delivered')
  ) then
    raise exception 'انتقال حالة الطلب غير مسموح من % إلى %', v_order.order_status, p_new_status;
  end if;

  update public.orders
  set order_status = p_new_status
  where id = p_order_id;

  return jsonb_build_object('success', true, 'order_status', p_new_status);
end;
$$;

revoke all on function public.mixone_guard_order_status_transition() from public;
revoke all on function public.mixone_advance_order_status(uuid, text) from public;
grant execute on function public.mixone_advance_order_status(uuid, text) to authenticated;
