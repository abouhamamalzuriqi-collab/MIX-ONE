begin;

select plan(21);

select ok(
  not has_function_privilege('anon', 'public.mixone_create_order(jsonb)', 'execute'),
  'anonymous visitors cannot call the order-creation RPC'
);

select ok(
  has_function_privilege('authenticated', 'public.mixone_create_order(jsonb)', 'execute'),
  'authenticated customers can call the order-creation RPC'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_set_order_customer()', 'execute')
  and not has_function_privilege('authenticated', 'public.mixone_set_order_customer()', 'execute'),
  'order ownership trigger function is not exposed as a client RPC'
);

select ok(
  (select c.relrowsecurity from pg_catalog.pg_class c
   where c.oid = 'public.orders'::regclass),
  'orders has row-level security enabled'
);

select ok(
  (select c.relrowsecurity from pg_catalog.pg_class c
   where c.oid = 'public.order_items'::regclass),
  'order_items has row-level security enabled'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_policies
    where schemaname = 'public' and tablename = 'orders'
      and policyname = 'customers read own orders'
      and cmd = 'SELECT'
      and qual like '%auth.uid%'
  ),
  'customers can read only orders linked to their authenticated identity'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_policies
    where schemaname = 'public' and tablename = 'order_items'
      and policyname = 'customers read own order items'
      and cmd = 'SELECT'
      and qual like '%customer_id%'
      and qual like '%auth.uid%'
  ),
  'customers can read only order lines belonging to their own orders'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_confirm_order_sale(uuid)', 'execute'),
  'anonymous sessions cannot invoke the sale confirmation RPC'
);
select ok(
  has_function_privilege('authenticated', 'public.mixone_confirm_order_sale(uuid)', 'execute'),
  'authenticated sessions have execute permission for the sale confirmation RPC'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_cancel_order(uuid)', 'execute'),
  'anonymous sessions cannot invoke order cancellation'
);
select ok(
  has_function_privilege('authenticated', 'public.mixone_cancel_order(uuid)', 'execute'),
  'authenticated sessions have execute permission for order cancellation'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_delete_orders(uuid[])', 'execute'),
  'anonymous sessions cannot invoke bulk order deletion'
);
select ok(
  has_function_privilege('authenticated', 'public.mixone_delete_orders(uuid[])', 'execute'),
  'authenticated sessions have execute permission for the guarded bulk order deletion RPC'
);
select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_delete_orders'
      and position('public.is_admin()' in pg_catalog.lower(p.prosrc)) > 0
  ),
  'bulk order deletion enforces the administrator role inside the database'
);

select ok(
  not has_function_privilege('anon', 'public.mixone_advance_order_status(uuid,text)', 'execute'),
  'anonymous sessions cannot invoke fulfilment status transitions'
);
select ok(
  has_function_privilege('authenticated', 'public.mixone_advance_order_status(uuid,text)', 'execute'),
  'authenticated sessions have execute permission for fulfilment status transitions'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_create_order'
      and position('for update' in pg_catalog.lower(p.prosrc)) > 0
  ),
  'checkout locks the selected city inventory row during stock validation'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_create_order'
      and position('v_reserved_quantity' in pg_catalog.lower(p.prosrc)) > 0
      and position('stock_deducted_at is null' in pg_catalog.lower(p.prosrc)) > 0
  ),
  'checkout accounts for quantities reserved by other active orders'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_create_order'
      and position('v_payment_method <> ''cod''' in pg_catalog.lower(p.prosrc)) > 0
  ),
  'checkout rejects online payment while that payment method is disabled'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_confirm_order_sale'
      and position('stock_deducted_at is not null' in pg_catalog.lower(p.prosrc)) > 0
      and position('already_deducted' in pg_catalog.lower(p.prosrc)) > 0
  ),
  'sale confirmation is idempotent and does not deduct stock twice'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_confirm_order_sale'
      and position('public.is_admin()' in pg_catalog.lower(p.prosrc)) > 0
  )
  and exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'mixone_cancel_order'
      and position('public.is_admin()' in pg_catalog.lower(p.prosrc)) > 0
  ),
  'sale confirmation and cancellation enforce the administrator role in the database'
);

select * from finish();

rollback;
