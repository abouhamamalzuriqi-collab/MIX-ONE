# MIX ONE Classifieds — Safe implementation plan

## Current baseline (2026-12-31)

- The active application entry point is the classifieds interface in `index.html` on `main`.
- The interface currently stores demo users, listings, favourites and reports in browser `localStorage`.
- This is a single-browser prototype, not a shared multi-user service. Browser storage is editable and cannot enforce identity, ownership, seller permissions, consent, or moderation.
- The classifieds interface does not call Supabase. The existing MIX ONE storefront database remains separate and must not be repurposed casually.
- Firebase Hosting publishes the static frontend. A successful hosting deployment does not make local demo data persistent or shared.

## Non-negotiable safety constraints

1. Work on `main` only. Do not create development branches.
2. Do not create paid projects, paid database branches, upgrades, subscriptions, or services.
3. Do not edit, delete, migrate, or seed the storefront backup branch or its data.
4. Do not apply a production database migration until it has been reviewed and tested locally and shown not to alter storefront tables, policies, triggers, or data.
5. Never describe localStorage checks as secure authentication or server-side authorization.
6. Do not deploy a backend that cannot be tested within currently available free resources.

## Recommended implementation sequence

### Phase A — Stabilize the prototype
- Keep demo mode explicitly labelled.
- Ensure every demo-only action is visibly described as local to this browser.
- Validate form inputs and prevent unsafe URL schemes before rendering user-provided links or images.
- Add regression checks for consent version changes, seller-only controls, listing ownership, and data export/deletion behavior in demo mode.
- Keep the production storefront backup untouched.

### Phase B — Design an isolated classifieds data model
Before any migration, inspect the live project's current schema and policies read-only. Propose a separate namespace/schema for classifieds, with no dependencies on storefront order, inventory, product, or customer tables.

Candidate entities:
- `classified_profiles`: auth user id, display name, phone, role, profile status.
- `classified_consents`: user id, policy version, accepted timestamp, policy type.
- `classified_listings`: owner id, category, title, description, price, city, status, created/updated timestamps.
- `classified_listing_images`: listing id, storage object key, sort order.
- `classified_favorites`: user id and listing id.
- `classified_reports`: reporter id, listing id, reason, details, moderation status.

All tables need explicit RLS policies. Seller ownership and moderation must be enforced by the database, never by localStorage or hidden UI buttons. Public reads should expose only approved/active listings and safe profile fields.

### Phase C — Authentication and consent
- Use the currently available authentication provider only if its free limits and configuration are confirmed.
- Require an authenticated user and current privacy/terms acceptance before listing creation or buyer contact.
- Record consent server-side with a policy version and timestamp; do not trust a browser boolean.
- Define role changes and account recovery without exposing privileged service keys in the frontend.

### Phase D — Listings, media and moderation
- Create, edit, pause, mark sold, renew, and delete only listings owned by the authenticated seller.
- Validate and limit image uploads; use private or appropriately scoped storage rules.
- Save reports server-side and provide a restricted moderation workflow.
- Add rate limits/abuse controls where supported by the existing free infrastructure.

#### Mandatory pre-publication content gate
- Treat every new listing and every edit as untrusted until the complete moderation pipeline finishes.
- Inspect the title, description, category, seller-supplied labels, and every uploaded image; do not inspect only the first image.
- Normalize Arabic text (diacritics, tatweel, alef variants, spacing, punctuation, and common obfuscation) and apply a maintained policy taxonomy for prohibited goods, illegal services, sexual/exploitative content, harassment, fraud, and dangerous items.
- Run image-content moderation against the actual decoded image pixels, not only the filename, MIME type, extension, or client-side metadata. Reject or quarantine explicit sexual content, exploitative imagery, prohibited goods, and clearly unsafe material.
- Do not publish images or listing details publicly while checks are pending. The server must own the state transition; acceptable states include pending_review, approved, and rejected.
- Auto-reject high-confidence policy violations and retain a reason code for authorized moderators. Send uncertain/low-confidence cases to restricted human review rather than silently approving them.
- Re-run the complete checks on every edit and image replacement. A previously approved listing must not remain public while changed content is being checked.
- Enforce the publication gate in server/database authorization and storage access rules. A frontend-only filter or a localStorage flag is never sufficient.
- Keep moderation provider selection open until privacy, accuracy, retention, data location, and free-tier limits are verified. Do not enable any paid image/text moderation API, subscription, or usage-billed service without the user's explicit approval.
- Until a real server-side image moderation service is available and tested, clearly label image moderation as unavailable in the prototype; do not claim that browser-side checks can recognize prohibited image content.

### Phase E — Verification before public launch
- Test unauthenticated access, cross-user reads/writes, seller ownership, stale consent, malicious input, image access, report visibility, and moderation permissions.
- Run migrations against a local disposable database first.
- Review migration diffs for any reference to storefront tables, policies, triggers, functions, or data.
- Only after passing tests and a separate explicit approval, consider applying an isolated migration to the existing project. If free capacity or safe isolation cannot be verified, keep the prototype and do not deploy backend changes.

## Current completion status

- Frontend prototype: published.
- Shared accounts and shared listings: not implemented.
- Server-side consent enforcement: not implemented.
- Secure seller ownership and authorization: not implemented.
- Server-side reports/moderation: not implemented.
- Classifieds backend schema: not implemented.
- Storefront database changes for classifieds: none made as part of this plan.
