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
