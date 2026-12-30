# MIX ONE Classified Platform — Security & Acceptance Test Matrix

**Status:** preparation only. No SQL, policy, Auth setting, production data, or Firebase production deployment was changed by this document.

## Environment boundary
- Current Supabase production project: `uanwnanhiwcyivaxzqua` (MIX-ONE, Free plan, ACTIVE_HEALTHY).
- This project still contains the existing store tables and records (`profiles`, `categories`, `orders`, `order_items`, `cities`, `product_city_inventory`, `customer_messages`). It is not an isolated classifieds database.
- Do not create classifieds tables here, change its Auth settings, or repurpose store tables for classifieds.
- A separate Supabase development branch was quoted at **$0.01344/hour**. It has not been created.

## Required roles and scenarios

| Actor | Action | Expected result |
|---|---|---|
| Visitor | Browse listings | Only approved, active, unexpired public listings are visible |
| Visitor | Open seller contact | Must sign in and accept current Privacy Policy and Terms first |
| Buyer | Contact seller | Allowed only after authenticated session and current consent |
| Buyer | Create/edit/pause/sell/delete listing | Denied |
| Seller A | Create listing | Allowed after authenticated session, seller capability, and current consent |
| Seller A | Edit own listing | Allowed for permitted fields only |
| Seller A | Change owner_id to Seller B | Denied by database policy |
| Seller A | Edit Seller B listing | Denied |
| Seller A | Approve own listing or alter moderation status | Denied |
| Signed-in user | Submit report | Allowed; reporter identity is derived from auth.uid() |
| Seller | Read all reports | Denied |
| Admin | Review reports and moderate listings | Allowed only through trusted admin authorization |
| Blocked account | Post/contact | Denied server-side even if the client is modified |
| Any actor | Upload more than five images or oversized/unsupported files | Rejected server-side |

## Consent acceptance tests
1. New account cannot complete sign-up/login flow without explicitly accepting both Privacy Policy and Terms.
2. Acceptance stores user ID, policy key, exact version, and server timestamp.
3. Changing the policy version invalidates the prior acceptance for restricted actions.
4. A client cannot forge acceptance by editing localStorage or request payload.
5. Acceptance history is append-only and cannot be edited/deleted by the user.
6. Posting, contacting, reporting, and paid promotion each enforce the appropriate server-side consent rule.

## RLS and API tests before any production cutover
- Run tests with separate JWTs for visitor/anon, buyer, Seller A, Seller B, blocked user, and admin.
- Test SELECT, INSERT, UPDATE, DELETE and RPC execution separately.
- For every UPDATE policy, assert both `USING` and `WITH CHECK` prevent changing owner IDs and moderation fields.
- Verify every exposed table has RLS enabled and least-privilege grants.
- Verify public reads cannot reveal phone numbers or private profile fields beyond the explicit public listing contact field.
- Verify storage paths cannot be guessed to read another seller's private/unpublished images.
- Verify reports and moderation notes are invisible to non-admin users.
- Verify service-role secrets never appear in browser bundles, HTML, source maps, or client requests.

## Existing production security review — findings only
The current Supabase security advisor returned warnings on the existing store project:
- Three `SECURITY DEFINER` functions executable by anon: `handle_new_user()`, `is_admin()`, and `mixone_attach_order_customer()`.
- Eight `SECURITY DEFINER` functions executable by authenticated users, including order and profile routines.
- Leaked-password protection is disabled.
- `public.set_updated_at` has a mutable search_path warning.

These findings require function-by-function review of intended callers and existing app dependencies. **Do not bulk-revoke EXECUTE or change function security on production as part of classifieds work**; doing so could break the working store. Address them in a separately tested security change with explicit production approval.

## Release gates
- [ ] Isolated development database approved and provisioned with no production customer/order data.
- [ ] Classified schema and migrations reviewed.
- [ ] RLS tests pass for all actors above.
- [ ] Trusted server operations and admin moderation are implemented.
- [ ] Image storage and limits are enforced server-side.
- [ ] Browser integration uses publishable key only; no service-role secret.
- [ ] Cross-device account/listing/report tests pass.
- [ ] Mobile browser and Android WebView smoke tests pass.
- [ ] User reviews the preview and explicitly approves production migration/deployment.

Until every release gate is satisfied, the current localStorage prototype is a demo, not a production-ready classifieds service.
