# MIX ONE — Live Supabase baseline audit

Audit date: 2026-12-28

## Scope and safety

This document records read-only observations from the configured live Supabase project. No SQL writes, migrations, schema changes, or data updates were executed during this audit.

**Do not apply migrations 009 or 013–022 blindly to the live project.** The live database is a hybrid/partially migrated state, and its migration history does not identify which SQL files were applied.

## Observed live state

- Supabase migration history returned an empty list.
- The public schema currently contains eight application tables: `categories`, `cities`, `customer_messages`, `order_items`, `orders`, `product_city_inventory`, `products`, and `profiles`.
- RLS is enabled on all eight tables.
- `profiles` already contains extended fields including `email`, `phone`, `city`, `location`, `governorate`, `district`, `address`, `gender`, `avatar_url`, `is_blocked`, and `block_reason`.
- `customer_messages` exists, indicating that at least part of the extended customer-profile/message schema is present.
- `customer_recovery_requests` does not exist.
- `public.mixone_normalize_phone(text)` does not exist.
- No customer profile currently has a non-null phone value in the audited table.
- The orders table still has the legacy trigger `mixone_attach_order_customer_trigger` invoking `mixone_attach_order_customer()`.
- The newer `mixone_set_order_customer()` function was not found in the live project.
- The live project has a `mixone_update_my_profile_v2` RPC, but its current definition uses a mutable `search_path` and calls the missing phone-normalization function. Its behavior therefore must not be assumed to match migration 022.
- The legacy `mixone_update_my_profile(...)` RPC remains callable by authenticated users in the live project.
- The shared `set_updated_at()` trigger function has no pinned `search_path`.

## Consequences

1. Recovery migrations 017–020 cannot be applied safely because their prerequisite recovery table and columns are absent.
2. Migration 016 depends on `mixone_normalize_phone(text)`, which is introduced by migration 015 and is absent from the live database.
3. Migration 009 has not been reflected in the current order trigger: the live project still uses the legacy attachment trigger.
4. Migration 022 is intended to harden several of these live functions, but it must only run after its prerequisite functions and tables are confirmed.
5. The empty migration history is not proof that no migrations were ever run; it means the project cannot be reconciled by trusting the migration ledger alone.

## Required safe reconciliation sequence

1. Take and verify a restorable database backup before any write operation.
2. Export the complete live schema, including tables, constraints, indexes, triggers, functions, grants, policies, extensions, and Storage policies.
3. Compare the export against the intended baseline and migrations 002–022. Identify which objects are present, absent, or different.
4. Prepare a reviewed baseline/reconciliation plan that preserves existing customer, order, product, and inventory data.
5. Test the plan against a separate disposable Supabase database before touching production.
6. Apply the approved reconciliation in controlled, ordered steps; then record a truthful migration baseline so future deployments can use migration history safely.
7. Run pgTAP/SQL tests, Auth OTP and email tests, and customer/admin end-to-end tests before declaring the recovery flow ready.

## Current branch changes to include in the next validation

- Migration 022 uses conditional revokes for either the newer or legacy order trigger function.
- Migration 022 revokes the obsolete customer profile RPC and hardens `set_updated_at()` with an empty `search_path` and trigger-only execution.
- Migration 022 fixes the dollar-quoted `DO` block.
- The customer profile security test covers 11 assertions. The count has been checked statically; the pgTAP suite has not yet been executed.
- The recovery UI now labels a registration contact email as potentially unverified and not necessarily linked to Supabase Auth.

## Explicitly not done

- No live migration was applied.
- No production data was changed.
- No migration baseline was fabricated or inserted.
- No claim is made that pgTAP, OTP, email recovery, or full end-to-end tests have passed.

## Read-only check of the other existing Supabase project

A second Supabase project was visible in the same account during the follow-up environment check. Its public schema is a different, older application model (`categories`, `products`, `orders`, `cart`, `store_settings`, and `admins`), with zero rows in those tables and no recorded migrations. It does not match the current MIX ONE schema (`profiles`, city-level inventory, order items, customer messages, and UUID-based customer/auth relationships). Therefore it must not be treated as a ready-made MIX ONE staging database or have the current migrations applied to it without an explicit decision and separate compatibility review.

The configured MIX ONE project remains the live project referenced by `index.html`; its existing customer/order/catalog data and empty migration history make it unsuitable for destructive test setup. No project was created, no branch was created, and no database writes were made during this check.


## Follow-up read-only verification — 2026-12-28 (after migrations 023–024 were added)

This follow-up queried the configured live project again. It performed reads only; no DDL, DML, Auth-setting changes, or migration writes were made.

### Current live inventory

- The migration ledger is still empty (list_migrations returned no entries).
- The public schema still has eight application tables, all with RLS enabled. The live table inventory currently reports 3 profile rows, 13 categories, 5 products, 1 order, 1 order item, 2 cities, 10 city-inventory rows, and 0 customer-message rows. These counts are observations, not test fixtures.
- The live function inventory includes mixone_attach_order_customer(), mixone_create_order(jsonb), mixone_confirm_order_sale(uuid), mixone_delete_orders(uuid[]), both legacy and v2 profile RPCs, handle_new_user(), is_admin(), and set_updated_at().
- The live function inventory does not include mixone_normalize_phone(text), mixone_submit_account_recovery_request(text,text), mixone_set_order_customer(), mixone_cancel_order(uuid), mixone_advance_order_status(uuid,text), mixone_guard_order_status_transition(), mixone_set_customer_block(uuid,boolean,text), or mixone_guard_city_inventory_reservations().
- Read-only privilege inspection reports anonymous EXECUTE currently available on several SECURITY DEFINER routines, including handle_new_user(), is_admin(), and the legacy order-attachment trigger function. Trigger-only routines should not be treated as callable client APIs; the intended revocations in later migrations have not been applied to this live state.

### Newly confirmed migration blockers

1. Migration 022 is not directly applicable to the current live schema. It contains unconditional revokes for routines such as mixone_cancel_order(uuid) and mixone_advance_order_status(uuid,text), which are absent from the live inventory. Its function body also assumes prerequisites such as mixone_normalize_phone(text), which is absent. Applying it as-is is expected to fail before completing its intended hardening.
2. Migration 023 is not directly applicable. It unconditionally alters several absent functions, including mixone_cancel_order, mixone_advance_order_status, mixone_guard_order_status_transition, mixone_set_order_customer, mixone_set_customer_block, and mixone_guard_city_inventory_reservations. It also assumes the newer order-customer function name while live currently has the legacy attachment function.
3. Migration 024 depends on the recovery submission RPC existing. The live inventory does not contain mixone_submit_account_recovery_request(text,text), so the migration's explicit regprocedure reference cannot be assumed to resolve before migration 014 and its prerequisites are installed.
4. Migrations 017–020 remain dependent on the recovery table and columns introduced by earlier recovery migrations. The recovery table is absent from the live inventory; these files cannot be run independently.
5. The live function privilege inventory confirms that intended revocations in migrations 021–024 have not been reflected consistently in production. This reinforces the need for a reconciled baseline rather than a blind sequence of migrations.

### Required next action before any production write

Prepare a separately reviewed reconciliation migration/plan from the actual exported live schema, not from the empty migration ledger. It must account for legacy trigger names and function signatures, verify every prerequisite before each DDL statement, preserve all existing rows and stock/order state, and be rehearsed against a disposable database. No production migration should be run until that plan and a restorable backup are verified and separately approved.

**Safety boundary:** This document is an audit record only. It does not authorize production schema changes, Auth configuration changes, or data writes.


## Follow-up read-only privilege and trigger audit — 2026-12-28

This follow-up inspected the live function definitions, effective EXECUTE ACL entries, and public-schema triggers. Reads only; no database writes or privilege changes were made.

### Confirmed live SECURITY DEFINER grants

The live ACL explicitly grants EXECUTE to `PUBLIC` (and therefore makes the routines callable through inherited public privileges) on:

- `public.handle_new_user()` — trigger function.
- `public.is_admin()` — helper used by authenticated RLS policies.
- `public.mixone_attach_order_customer()` — order INSERT trigger function.

The live ACL has explicit `authenticated` grants on the customer/admin RPCs `mixone_create_order(jsonb)`, `mixone_confirm_order_sale(uuid)`, `mixone_delete_orders(uuid[])`, and both profile-update RPCs. The latter legacy profile RPC remains callable on live production until the appropriate reconciled hardening is safely applied.

The live `mixone_validate_customer_message()` trigger function is SECURITY DEFINER but its ACL is limited to the owner (`postgres`); it is not exposed as a client RPC.

### Trigger inventory confirmed

- `orders` INSERT uses the legacy `mixone_attach_order_customer()` trigger.
- `customer_messages` INSERT uses `mixone_validate_customer_message()`.
- `categories` INSERT/UPDATE uses `mixone_prevent_category_cycle()`.
- Timestamp triggers on categories, cities, orders, inventory, products, and profiles use `set_updated_at()`.

The live definitions show `is_admin()` has an empty search_path and checks `auth.uid()` against the admin role in `profiles`. The live `handle_new_user()` and `mixone_attach_order_customer()` definitions have pinned but non-empty search paths. The live `set_updated_at()` function has no pinned search_path.

### Migration 024 interaction that must be preserved

Migration 024 removes `PUBLIC` and `anon` EXECUTE from every public SECURITY DEFINER routine except the recovery-submission RPC. On a database where migration 022 has already explicitly granted `is_admin()` to `authenticated`, this preserves that explicit authenticated grant. However, the current live ACL has only the `PUBLIC` grant for `is_admin()` and no explicit `authenticated` grant. Applying migration 024 by itself after satisfying its recovery-function prerequisite would therefore remove the privilege that authenticated RLS policies need to call `is_admin()`.

Migration 024 also references `public.mixone_submit_account_recovery_request(text,text)` through an unconditional `::regprocedure` cast in its loop predicate and a direct GRANT. The function is absent from the current live database, so migration 024 is not independently portable to this baseline.

**Required correction before any live rollout:** make migration 024 conditional on the recovery RPC existing, and explicitly grant `is_admin()` to `authenticated` after revoking inherited public/anonymous execution. Keep trigger-only functions unavailable to client roles, while preserving explicit authenticated grants on intended RPCs. Test the final privilege matrix against the exact live baseline and verify representative authenticated RLS reads before production approval.

### Safety boundary

These findings are diagnostic only. No ACLs, functions, triggers, tables, customer records, orders, inventory, Auth settings, or migration history were changed.
