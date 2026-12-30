# MIX ONE Classified Platform — Backend Plan (Draft)

**Status:** design only; not a migration. Target is an isolated development backend after explicit approval. Do not apply this design to production Supabase.

## Existing foundation reviewed
The repository already has customer/admin profiles, catalogue and order tables, city inventory, customer profile/message support, and hardened profile/admin routines. Classified ads must remain separate from store products and orders: MIX ONE hosts listings and does not become a party to transactions.

## Proposed data model

### `public.classified_ads`
- `id uuid primary key`, `owner_id uuid references auth.users(id)`
- `category_id uuid`, `title text`, `description text`, `price_yer bigint null`
- `city_id uuid null`, `contact_phone text`
- `status`: draft / active / paused / sold / removed
- `moderation_status`: pending / approved / rejected / flagged
- `published_at`, `expires_at`, `created_at`, `updated_at`

### `public.classified_ad_images`
- `id uuid`, `ad_id uuid references classified_ads on delete cascade`
- `storage_path text`, `sort_order smallint`, `created_at`
- Maximum five images enforced in a trusted server operation, not by trusting browser input.

### `public.classified_reports`
- `id uuid`, `ad_id uuid references classified_ads on delete set null`
- `reporter_id uuid null references auth.users(id)`, `reason text`, `details text`
- `status text default 'pending'`, `reviewed_by uuid`, `reviewed_at`, `resolution_note`, `created_at`

### `public.classified_account_preferences`
- `user_id uuid primary key references auth.users(id)`
- `account_mode`: buyer / seller / both
- This is a capability preference, not an authority role. Keep the existing protected `profiles.role` customer/admin field as the only admin authority source.

### `public.policy_acceptances`
- `id uuid`, `user_id uuid references auth.users(id)`, `policy_key text`, `version text`, `accepted_at timestamptz`
- Append-only acceptance history; server validates the current policy version before restricted actions.

## Authorization requirements
1. Public visitors read only approved, active, non-expired ads.
2. Owners create ads and read their own ads, including paused/sold/pending.
3. Owner update/delete is restricted by `auth.uid()`; never trust a client-submitted owner id.
4. Sellers cannot approve their own ads or edit moderation fields.
5. Signed-in users may submit reports; reporter identity comes from `auth.uid()`.
6. Only the trusted existing admin check (`public.is_admin()`) may view all reports, moderate ads, block accounts, or resolve reports.
7. Never use user-editable metadata or localStorage to authorize administrators.
8. Enable RLS on every exposed table, use least-privilege grants, and use both `USING` and `WITH CHECK` for updates.
9. Use a private image bucket with policies tied to the authenticated owner and ad relationship.

## Account and consent
- Preserve the temporary preview decision: phone + password, no OTP for now; revisit verification later.
- The consent checkbox is UI only. Persist acceptance and validate it server-side before posting/contacting.
- Buyer/seller/both is separate from customer/admin authority.
- Blocked-account enforcement must run server-side, not just hide buttons.

## Implementation order
1. Obtain approval and provision an isolated development database with no production customer/order data.
2. Reconcile existing migrations and add the classified schema migration.
3. Add RLS tests for visitor, buyer, seller, another seller, and admin.
4. Implement trusted server/Edge Function operations for posting, editing, reporting, moderation, and blocking.
5. Add private image storage and upload constraints.
6. Connect the preview only after migrations and authorization tests pass.
7. Request separate explicit approval before any production migration or deployment.

## Explicit non-actions
- No migration was applied by this draft.
- No production Supabase project or customer/order data was changed.
- No paid project or branch was created.
- The current demo report form stores reports only on the local device; it does not alert an administrator.
- Current demo account and ownership checks are not security boundaries.
