begin;

select plan(54);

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



-- SECURITY DEFINER order routines must not inherit a caller-controlled path.
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_create_order(jsonb)'::regprocedure),
  'order creation pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_confirm_order_sale(uuid)'::regprocedure),
  'sale confirmation pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_cancel_order(uuid)'::regprocedure),
  'order cancellation pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_delete_orders(uuid[])'::regprocedure),
  'bulk order deletion pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_guard_order_status_transition()'::regprocedure),
  'order status trigger pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_advance_order_status(uuid,text)'::regprocedure),
  'order status RPC pins an empty search_path'
);


select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_set_order_customer()'::regprocedure),
  'order ownership trigger pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_update_my_profile(text,text,text,text,text,text)'::regprocedure),
  'retired legacy profile RPC pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_set_customer_block(uuid,boolean,text)'::regprocedure),
  'customer moderation RPC pins an empty search_path'
);
select ok(
  (select p.proconfig @> array['search_path=""']
   from pg_catalog.pg_proc p
   where p.oid = 'public.mixone_guard_city_inventory_reservations()'::regprocedure),
  'inventory reservation trigger pins an empty search_path'
);


select ok(
  not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure('public.mixone_attach_order_customer()')
      and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""'])
  ),
  'legacy order ownership trigger pins an empty search_path when present'
);

-- Exercise the order-management RPCs with real JWT identities and temporary
-- fixtures. The surrounding transaction rolls back users, catalogue rows,
-- inventory, and orders after pgTAP finishes.
create temporary table order_admin_test_context (
  customer_id uuid not null,
  admin_id uuid not null,
  city_id uuid,
  product_id uuid,
  cancel_order_id uuid,
  delete_order_id uuid,
  sale_order_id uuid
) on commit drop;

grant select, insert, update on order_admin_test_context to authenticated;

insert into order_admin_test_context(customer_id, admin_id, city_id, product_id)
values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid());

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select customer_id, 'authenticated', 'authenticated',
       customer_id::text || '@mixone-test.invalid', '',
       now(), '{"provider":"email","providers":["email"]}'::jsonb,
       '{"display_name":"MIX ONE test customer"}'::jsonb, now(), now()
from order_admin_test_context
union all
select admin_id, 'authenticated', 'authenticated',
       admin_id::text || '@mixone-test.invalid', '',
       now(), '{"provider":"email","providers":["email"]}'::jsonb,
       '{"display_name":"MIX ONE test admin"}'::jsonb, now(), now()
from order_admin_test_context;

update public.profiles
set role = 'admin'
where id = (select admin_id from order_admin_test_context);

insert into public.cities(id, name, governorate, is_active)
select city_id, 'pgTAP-' || city_id::text, 'Test', true
from order_admin_test_context;

insert into public.products(id, name, description, price_yer, stock_quantity, is_active, sku)
select product_id, 'pgTAP test product', 'Temporary order RPC fixture',
       100, 0, true, 'PGTAP-' || product_id::text
from order_admin_test_context;

insert into public.product_city_inventory(product_id, city_id, quantity)
select product_id, city_id, 5
from order_admin_test_context;

set local role authenticated;
select set_config('request.jwt.claim.sub',
                  (select customer_id::text from order_admin_test_context), true);

update order_admin_test_context
set cancel_order_id = (
  public.mixone_create_order(jsonb_build_object(
    'customer_name', 'MIX ONE test customer',
    'phone', '967700000001',
    'governorate', 'Test',
    'district', 'Test',
    'address', 'Temporary test address',
    'city_id', city_id,
    'items', jsonb_build_array(jsonb_build_object('product_id', product_id, 'quantity', 1))
  )) ->> 'id'
)::uuid;

update order_admin_test_context
set delete_order_id = (
  public.mixone_create_order(jsonb_build_object(
    'customer_name', 'MIX ONE test customer',
    'phone', '967700000001',
    'governorate', 'Test',
    'district', 'Test',
    'address', 'Temporary test address',
    'city_id', city_id,
    'items', jsonb_build_array(jsonb_build_object('product_id', product_id, 'quantity', 1))
  )) ->> 'id'
)::uuid;

update order_admin_test_context
set sale_order_id = (
  public.mixone_create_order(jsonb_build_object(
    'customer_name', 'MIX ONE test customer',
    'phone', '967700000001',
    'governorate', 'Test',
    'district', 'Test',
    'address', 'Temporary sale test address',
    'city_id', city_id,
    'items', jsonb_build_array(jsonb_build_object('product_id', product_id, 'quantity', 1))
  )) ->> 'id'
)::uuid;

select throws_ok(
  format('select public.mixone_cancel_order(%L::uuid)',
         (select cancel_order_id from order_admin_test_context)),
  'P0001',
  'غير مصرح: إلغاء الطلبات متاح للمدير فقط',
  'a signed-in customer cannot cancel an order'
);

select throws_ok(
  format('select public.mixone_delete_orders(array[%L::uuid])',
         (select delete_order_id from order_admin_test_context)),
  'P0001',
  'غير مصرح: حذف الطلبات متاح للمدير فقط',
  'a signed-in customer cannot delete an order'
);

select throws_ok(
  format('select public.mixone_confirm_order_sale(%L::uuid)',
         (select sale_order_id from order_admin_test_context)),
  'P0001',
  'غير مصرح: هذه العملية للمدير فقط',
  'a signed-in customer cannot confirm a sale'
);

reset role;
update public.profiles
set role = 'admin'
where id = (select admin_id from order_admin_test_context);

set local role authenticated;
select set_config('request.jwt.claim.sub',
                  (select admin_id::text from order_admin_test_context), true);

select lives_ok(
  format('select public.mixone_set_customer_block(%L::uuid, true, %L)',
         (select customer_id from order_admin_test_context),
         'Temporary pgTAP blocked-customer fixture'),
  'an administrator can block a customer for checkout enforcement testing'
);

reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub',
                  (select customer_id::text from order_admin_test_context), true);

select throws_ok(
  format(
    'select public.mixone_create_order(%L::jsonb)',
    jsonb_build_object(
      'customer_name', 'MIX ONE blocked test customer',
      'phone', '967700000001',
      'governorate', 'Test',
      'district', 'Test',
      'address', 'Temporary blocked test address',
      'city_id', (select city_id from order_admin_test_context),
      'items', jsonb_build_array(jsonb_build_object(
        'product_id', (select product_id from order_admin_test_context),
        'quantity', 1
      ))
    )::text
  ),
  'P0001',
  'هذا الحساب موقوف عن إرسال الطلبات',
  'a blocked customer cannot create a new order'
);

reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub',
                  (select admin_id::text from order_admin_test_context), true);

select is(
  public.mixone_cancel_order(
    (select cancel_order_id from order_admin_test_context)
  ) ->> 'success',
  'true',
  'an administrator can cancel an eligible pending order'
);

select is(
  (select order_status from public.orders
   where id = (select cancel_order_id from order_admin_test_context)),
  'cancelled',
  'administrator cancellation persists the cancelled state'
);

select is(
  public.mixone_delete_orders(
    array[(select delete_order_id from order_admin_test_context)]
  ) ->> 'deleted_count',
  '1',
  'an administrator can delete an eligible unpaid order'
);

select is(
  exists (
    select 1 from public.orders
    where id = (select delete_order_id from order_admin_test_context)
  ),
  false,
  'administrator deletion removes the eligible order row'
);

reset role;

select throws_ok(
  format(
    'update public.product_city_inventory set quantity = 0 where product_id = %L::uuid and city_id = %L::uuid',
    (select product_id from order_admin_test_context),
    (select city_id from order_admin_test_context)
  ),
  '23514',
  'لا يمكن خفض مخزون المدينة إلى 0؛ توجد 1 قطعة محجوزة في طلبات نشطة',
  'the database rejects reducing city inventory below an active order reservation'
);

select is(
  (select quantity from public.product_city_inventory
   where product_id = (select product_id from order_admin_test_context)
     and city_id = (select city_id from order_admin_test_context)),
  5,
  'rejected inventory reduction leaves the city stock quantity unchanged'
);

set local role authenticated;
select set_config('request.jwt.claim.sub',
                  (select admin_id::text from order_admin_test_context), true);

select ok(
  (
    select
      sale_result ->> 'success' = 'true'
      and sale_result ->> 'already_deducted' = 'false'
    from (
      select public.mixone_confirm_order_sale(
        (select sale_order_id from order_admin_test_context)
      ) as sale_result
    ) as first_sale
  ),
  'the first administrator sale confirmation succeeds and deducts stock once'
);

select is(
  public.mixone_confirm_order_sale(
    (select sale_order_id from order_admin_test_context)
  ) ->> 'already_deducted',
  'true',
  'repeating sale confirmation reports that stock was already deducted'
);

select is(
  (select quantity from public.product_city_inventory
   where product_id = (select product_id from order_admin_test_context)
     and city_id = (select city_id from order_admin_test_context)),
  4,
  'sale confirmation deducts the ordered quantity from city inventory'
);

select is(
  public.mixone_confirm_order_sale(
    (select sale_order_id from order_admin_test_context)
  ) ->> 'already_deducted',
  'true',
  'repeating sale confirmation is idempotent'
);

select is(
  (select quantity from public.product_city_inventory
   where product_id = (select product_id from order_admin_test_context)
     and city_id = (select city_id from order_admin_test_context)),
  4,
  'repeating sale confirmation does not deduct inventory twice'
);

select is(
  public.mixone_advance_order_status(
    (select sale_order_id from order_admin_test_context), 'preparing'
  ) ->> 'order_status',
  'preparing',
  'an administrator can move a confirmed sale into preparation'
);

select is(
  public.mixone_advance_order_status(
    (select sale_order_id from order_admin_test_context), 'shipped'
  ) ->> 'order_status',
  'shipped',
  'an administrator can advance a prepared order to shipped'
);

select is(
  public.mixone_advance_order_status(
    (select sale_order_id from order_admin_test_context), 'delivered'
  ) ->> 'order_status',
  'delivered',
  'an administrator can advance a shipped order to delivered'
);

select throws_ok(
  format('select public.mixone_advance_order_status(%L::uuid, %L)',
         (select sale_order_id from order_admin_test_context), 'preparing'),
  'P0001',
  'انتقال حالة الطلب غير مسموح من delivered إلى preparing',
  'the database rejects an invalid backwards fulfilment transition'
);

select is(
  (select order_status from public.orders
   where id = (select sale_order_id from order_admin_test_context)),
  'delivered',
  'the final delivered order status is persisted'
);

select ok(
  (select stock_deducted_at is not null from public.orders
   where id = (select sale_order_id from order_admin_test_context)),
  'the confirmed sale retains its stock deduction timestamp'
);

reset role;

select * from finish();

rollback;
