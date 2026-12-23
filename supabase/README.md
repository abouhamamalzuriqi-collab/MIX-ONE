# MIX ONE — Supabase setup

This folder contains the initial PostgreSQL schema for the Yemen storefront.

## Included
- Customer/admin profiles linked to Supabase Auth.
- Categories and products, with prices stored as integer Yemeni rials.
- Orders and order items with order/payment status fields.
- Row Level Security (RLS): active catalogue is publicly readable; catalogue management is admin-only.
- Orders deliberately have no public table policies. They must be created and managed by a server-side Edge Function that validates product IDs, current prices, stock, and totals.

## Setup status
The schema is prepared but has **not** been applied to a Supabase project. No Supabase project, credentials, payment provider, or live order endpoint has been connected yet.

## Safe setup sequence
1. Create a Supabase project owned by the store operator.
2. Run `schema.sql` in the Supabase SQL Editor.
3. Create the first user through Supabase Auth.
4. Promote that user to admin from the SQL Editor:
   `update public.profiles set role = 'admin' where id = '<AUTH_USER_UUID>';`
5. Add the project URL and anon/publishable key to the frontend configuration. Keep the service_role/secret key only in Edge Function secrets.
6. Implement and test server-side order creation before accepting real customer orders.

Do not use the old browser-only password (1234) as a production admin login.
