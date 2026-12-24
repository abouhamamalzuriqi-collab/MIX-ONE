-- MIX ONE: admin-only bulk deletion of selected orders.
-- order_items are removed automatically through ON DELETE CASCADE.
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

  delete from public.orders
  where id = any(p_order_ids);

  get diagnostics v_deleted = row_count;

  return jsonb_build_object('success', true, 'deleted_count', v_deleted);
end;
$$;

revoke all on function public.mixone_delete_orders(uuid[]) from public;
grant execute on function public.mixone_delete_orders(uuid[]) to authenticated;
