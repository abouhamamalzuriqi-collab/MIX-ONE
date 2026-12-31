# MIX ONE Classifieds — Isolated backend blueprint

Status: architecture artifact only. No project, database, storage bucket, provider, secret, or hosted function is created by this document.

## Isolation boundary

The classifieds backend must be independent from the MIX ONE storefront data model. The storefront's existing Supabase project is not an acceptable target for classifieds migrations: its migration ledger is empty while its live schema contains real customer, order, product, city-inventory, and profile data, and the read-only audit documents a hybrid legacy state.

Before implementation, a separate already-available free environment must be positively identified and its limits verified. Do not create a new hosted project or database branch, enable billing, or use a usage-billed service without fresh explicit approval. If no suitable free isolated environment exists, keep the classifieds application in clearly labelled demo mode.

## Proposed service boundary

- Static web client: Firebase Hosting; untrusted input only.
- Auth boundary: authenticated classifieds identity, independent from storefront customer accounts.
- Listings API: validates ownership and listing fields; inserts submissions as private pending records.
- Media intake: uploads to a private quarantine bucket with server-generated object keys.
- Moderation worker: normalizes text, checks every image, and writes a server-owned decision.
- Publication API/view: exposes only active listings with an approved moderation decision and approved image set.
- Moderator API: restricted role, reason-required overrides, and append-only decision history.

No service-role key, moderation-provider secret, or privileged token may be embedded in browser code.

## Proposed data model (new isolated database only)

### `classified_profiles`
- `user_id uuid primary key` referencing the isolated Auth user.
- `display_name text not null`, `phone text`, `role text` constrained to buyer/seller/both.
- `status text` constrained to active/blocked/closed.
- timestamps.

### `classified_consents`
- `id uuid primary key`, `user_id uuid not null`.
- `policy_type text not null`, `policy_version text not null`, `accepted_at timestamptz not null`.
- Unique per user, policy type, and version; immutable to the client.

### `classified_listings`
- `id uuid primary key`, `owner_id uuid not null`.
- `category_id uuid`, `title text not null`, `description text not null`.
- `price numeric`, `currency text`, `city_code text`.
- `listing_status text` constrained to draft/pending/active/paused/sold/removed.
- `moderation_status text` constrained to pending_review/review_required/approved/rejected/removed.
- `policy_version text`, `submitted_at`, `created_at`, `updated_at`.
- Public visibility must be derived from server-owned status and moderation state, not a client-set boolean.

### `classified_listing_images`
- `id uuid primary key`, `listing_id uuid not null`, `owner_id uuid not null`.
- `object_key text not null unique`, `sort_order int not null`.
- `media_status text` constrained to quarantined/approved/rejected/removed.
- `content_sha256 text`, `mime_detected text`, `byte_size bigint`, dimensions, timestamps.
- Store private object keys only. Never persist a client-supplied public URL as proof of approval.

### `classified_moderation_decisions`
- `id uuid primary key`, `listing_id uuid not null`, optional image id.
- `decision text` constrained to approved/rejected/review_required.
- `policy_code text`, `policy_version text`, `decision_source text`.
- `provider_reference text` where appropriate; avoid storing raw sensitive provider payloads.
- `reviewer_id uuid` for human decisions, `reason_code text`, `created_at`.
- Append-only to ordinary users; corrections create a new decision record.

### `classified_reports`
- `id uuid primary key`, `listing_id uuid not null`, `reporter_id uuid`.
- `reason_code text not null`, bounded `details text`.
- `status text` constrained to open/triaged/resolved/dismissed.
- timestamps and restricted moderator resolution metadata.

### `classified_favorites`
- Composite primary key (`user_id`, `listing_id`), with owner-only read/write.

All foreign keys, indexes, check constraints, retention rules, and deletion behavior must be reviewed in migration tests before implementation.

## RLS and authorization contract

- Anonymous users cannot create, edit, delete, or approve listings.
- A seller can read and modify only their own private submissions; a seller cannot read another seller's pending or rejected listing.
- Public users can read only rows whose listing status is active and moderation status is approved.
- Clients cannot write moderation status, policy version, reason codes, reviewer identity, or decision history.
- Moderator operations require a server-verified moderator role; hiding controls in the UI is not authorization.
- Consent rows are written through a trusted server path and cannot be forged by a browser boolean.
- Reports are submitted by authenticated users and visible only to the reporter and authorized moderators.
- Profile public fields are explicitly allowlisted; phone and private account fields are not exposed through public listing queries.
- Storage access is independently enforced: quarantined/rejected objects are never publicly readable, even if an object key is guessed.
- Listing approval is atomic: every required text check and every image check must pass before public visibility changes.

## Moderation request contract

A trusted server function receives a listing identifier and reads the canonical fields and quarantined media from the database/storage. It does not trust a browser-provided moderation result.

1. Lock the listing and set `pending_review`; revoke any previous public approval immediately on edit.
2. Normalize Arabic/Unicode text and inspect title, description, category, subcategory, tags, seller display name, city, price/unit/condition text, and OCR text when an approved OCR service exists.
3. Decode each uploaded image, verify actual file format and dimensions, calculate a digest, and inspect every image. Reject malformed, active, oversized, or unsupported media.
4. Run the selected moderation capability only after privacy, Arabic coverage, retention, processing region, and cost constraints are approved.
5. Any high-confidence violation produces `rejected`; any timeout, provider error, unavailable model, or indeterminate result produces `review_required` and remains private.
6. Mark an image approved only after its own checks pass. A single unchecked or rejected image prevents listing publication.
7. In one trusted transaction, record the decision and set the listing active/approved only when all required checks pass.
8. On any edit, renewal with changed content, or image replacement, invalidate the previous approval and repeat the entire review.
9. Record policy version, decision source, reason code, and timestamps; minimize sensitive payload retention.

## Operational controls

- Apply per-user submission and report rate limits.
- Bound text lengths, image count, byte size, dimensions, and processing time.
- Make moderation idempotent using submission version plus image digest.
- Protect against replay and concurrent edits with a content version or row lock.
- Provide a controlled appeal path; do not reveal evasion-sensitive rules or model scores.
- Keep logs free of passwords, access tokens, private image URLs, and unnecessary personal data.
- Monitor queue age and failed jobs; provider outages must never fail open.
- Back up the isolated classifieds database independently of the storefront.

## Implementation gates

1. Confirm an existing isolated free environment and its quotas without creating or upgrading anything.
2. Approve the isolation boundary and data retention policy.
3. Implement migrations only in a disposable local database and test all RLS/storage rules.
4. Select a moderation provider only after privacy, accuracy, Arabic support, region, retention, and free-tier checks. No paid/usage-billed API without explicit approval.
5. Test every failure path, including timeout, malformed image, one-of-many image failure, edit during review, and guessed storage object keys.
6. Deploy only to the isolated classifieds environment after successful tests and explicit approval.

## Explicitly not implemented

This blueprint does not create a hosted backend, Auth users, tables, policies, storage buckets, moderation provider, or Edge Functions. The current public prototype remains localStorage-based and its image-content moderation is unavailable. The storefront database and backup remain outside this design.
