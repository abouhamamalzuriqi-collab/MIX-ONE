-- MIX ONE: pin SECURITY DEFINER order routines to an empty search_path.
-- All application objects referenced by these routines are schema-qualified.
-- Built-in PostgreSQL functions remain available through implicit pg_catalog lookup.

alter function public.mixone_create_order(jsonb)
  set search_path = '';

alter function public.mixone_confirm_order_sale(uuid)
  set search_path = '';

alter function public.mixone_cancel_order(uuid)
  set search_path = '';

alter function public.mixone_delete_orders(uuid[])
  set search_path = '';

alter function public.mixone_guard_order_status_transition()
  set search_path = '';

alter function public.mixone_advance_order_status(uuid, text)
  set search_path = '';

-- Legacy/profile and inventory-trigger SECURITY DEFINER routines still used
-- by existing triggers or retained for compatibility also receive the same
-- fixed path, even where client EXECUTE has already been revoked.
alter function public.mixone_set_order_customer()
  set search_path = '';

alter function public.mixone_update_my_profile(text, text, text, text, text, text)
  set search_path = '';

alter function public.mixone_set_customer_block(uuid, boolean, text)
  set search_path = '';

alter function public.mixone_guard_city_inventory_reservations()
  set search_path = '';

-- These two SECURITY DEFINER routines are trigger-only, never client RPCs.
-- Remove the default EXECUTE grants that otherwise expose them to anon.
revoke all on function public.mixone_guard_order_status_transition()
  from public, anon, authenticated;
revoke all on function public.mixone_guard_city_inventory_reservations()
  from public, anon, authenticated;

-- Older installations may still retain the previous order-ownership trigger
-- function name. Harden it only when present so clean rebuilds remain portable.
do $$
begin
  if pg_catalog.to_regprocedure('public.mixone_attach_order_customer()') is not null then
    execute 'alter function public.mixone_attach_order_customer() set search_path = ''''';
  end if;
end;
$$;
