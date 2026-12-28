-- Align the legacy private username-map constraint with the current storefront
-- contract (2-100 characters). Existing rows were already limited to 3-40,
-- so widening the accepted range does not rewrite or delete customer data.
alter table private.customer_login_names
  drop constraint if exists customer_login_names_username_length;

alter table private.customer_login_names
  add constraint customer_login_names_username_length
  check (char_length(username_norm) >= 2 and char_length(username_norm) <= 100);

grant usage on schema private to service_role;
grant all on table private.customer_login_names to service_role;
