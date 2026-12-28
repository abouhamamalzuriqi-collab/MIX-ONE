begin;

select plan(12);

select ok(
  exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'mixone_create_order'
      and p.prosecdef
  ),
  'order creation runs through a SECURITY DEFINER database function'
);

select ok(
  position('for update' in lower(pg_get_functiondef('public.mixone_create_order(jsonb)'::regprocedure))) > 0,
  'checkout locks the city inventory row before validating availability'
);

select ok(
  position('v_reserved_quantity' in lower(pg_get_functiondef('public.mixone_create_order(jsonb)'::regprocedure))) > 0
  and position('stock_deducted_at is null' in lower(pg_get_functiondef('public.mixone_create_order(jsonb)'::regprocedure))) > 0,
  'checkout accounts for quantities reserved by active orders'
);

select ok(
  position('set stock_deducted_at = now()' in lower(pg_get_functiondef('public.mixone_confirm_order_sale(uuid)'::regprocedure)))
  < position('for v_item in' in lower(pg_get_functiondef('public.mixone_confirm_order_sale(uuid)'::regprocedure))),
  'sale deduction marks the order before reducing inventory in the same transaction'
);

select ok(
  position('old.stock_deducted_at is null or new.stock_deducted_at is null' in lower(pg_get_functiondef('public.mixone_guard_order_status_transition()'::regprocedure))) > 0,
  'new orders can become confirmed only after stock deduction is recorded'
);

select ok(
  exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public'
      and c.relname='orders'
      and t.tgname='mixone_guard_order_status_transition_trigger'
      and not t.tgisinternal
  ),
  'order status transition guard trigger is installed'
);

select ok(
  exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public'
      and c.relname='product_city_inventory'
      and t.tgname='mixone_guard_city_inventory_reservations_trigger'
      and not t.tgisinternal
  ),
  'city inventory reservation guard trigger is installed'
);

select ok(
  position('already_deducted' in lower(pg_get_functiondef('public.mixone_confirm_order_sale(uuid)'::regprocedure))) > 0,
  'sale confirmation is idempotent after stock has already been deducted'
);

select ok(
  position('stock_deducted_at is not null' in lower(pg_get_functiondef('public.mixone_delete_orders(uuid[])'::regprocedure))) > 0,
  'orders with deducted stock cannot be hard-deleted'
);

select ok(
  exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public'
      and c.relname='products'
      and t.tgname='mixone_guard_product_reservations_trigger'
      and not t.tgisinternal
  ),
  'legacy product stock and active product references are guarded'
);

select ok(
  position('o.city_id is null' in lower(pg_get_functiondef('public.mixone_guard_product_reservations()'::regprocedure))) > 0,
  'global stock edits account for legacy orders without a city'
);

select ok(
  position('tg_op = ''DELETE''' in lower(pg_get_functiondef('public.mixone_guard_product_reservations()'::regprocedure))) > 0,
  'products cannot be deleted while active orders still reference them'
);

select * from finish();

rollback;
