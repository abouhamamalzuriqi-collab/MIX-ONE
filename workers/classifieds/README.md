# MIX ONE Classifieds Worker (isolated, not deployed)

This directory is an implementation starter for the classifieds platform. It is
not connected to the existing MIX ONE storefront and is not deployed to
Cloudflare. No D1 database, R2 bucket, Worker service, account setting, or paid
resource has been created.

## Current behavior

- `worker.mjs` exposes a health check, public approved-listing reads, authenticated identity reads, authenticated report submission, and an administrator-only report queue/review API.
- Listing creation, editing, and deletion remain deliberately disabled (HTTP 503); report intake does not change listing visibility or content.
- Public listing queries require an active listing, a current listing-level
  approval decision, at least one image, and every image approved.
- Database failures and quota exhaustion return unavailable; the API never
  falls back to demo/localStorage data.
- `auth.mjs` verifies RS256 bearer tokens against exact configured issuer and
  audience values. The verifier is wired to the read-only identity and report
  routes, but no real identity provider or signing keys have been selected or configured.
- `GET /api/me` calls the token verifier and `access.mjs` to return the
  authenticated account only after D1 confirms active status, a valid role,
  and current privacy/terms consent. This is a read-only identity endpoint.
  It does not enable listing creation, editing, deletion, or publication.
- `moderation.mjs` is a conservative text-rule and decision contract. It is
  not a complete content classifier and does not inspect image pixels.
- An image cannot be approved unless a matching image-level moderation decision
  exists for the current listing content version.
- Adding, removing, or replacing an image invalidates the listing approval.
- D1 content-change triggers invalidate approval when core or extended seller
  text fields change, and when the seller display name changes. The schema
  tests cover extended text edits, seller-name edits, and JSON shape checks.
  Any future seller-editable listing column must be added to the relevant
  trigger and schema tests before the field is exposed in the product UI.
- Moderation decisions are append-only.
- Report evidence cannot be rewritten or deleted; a signed-in reporter can have only one open/triaged report per listing, and closure requires a reviewer plus a resolution reason.

## Files

- `worker.mjs`: fail-closed API with authenticated, rate-limited report intake and trusted-admin report review with database-enforced atomic audit; listing writes remain disabled.
- `auth.mjs`: provider-agnostic RS256 JWT verification contract.
- `auth.test.mjs`: token signature, issuer, audience, expiry, not-before, algorithm and tampering tests.
- `access.mjs`: trusted account and versioned-consent authorization.
- `access.test.mjs`: active/blocked account, role, consent and database-failure tests.
- `moderation.mjs`: normalized text rules and fail-closed decision contract covering title, description, categories, tags, seller name, price, currency, condition, unit, brand, model, location, delivery/payment terms, and configured custom text fields.
- `migrations/0001_initial.sql`: isolated classifieds schema.
- `migrations/0002_publication_guards.sql`: content and media invalidation.
- `migrations/0003_image_decision_guards.sql`: image-specific approval rules.
- `migrations/0004_report_audit_guards.sql`: active duplicate-report prevention, immutable submitted evidence, retained audit history, and accountable closure.
- `migrations/0005_report_rate_limits.sql`: atomic limit of five report submissions per account per UTC hour.
- `migrations/0006_admin_report_review.sql`: isolated admin allowlist and append-only report-review event history.
- `migrations/0007_atomic_report_review_audit.sql`: database trigger writes each status-change audit event atomically with the report update.
- `migrations/0008_extended_listing_moderation_fields.sql`: adds structured seller-entered text fields, validates JSON field shapes, and invalidates approvals when any extended field or seller display name changes.
- `migrations/0009_image_binding_guards.sql`: makes image identity/listing/owner bindings immutable and requires a current image-specific approval decision for every image before publication.
- `migrations/0010_require_approved_image_set.sql`: strengthens publication triggers to require at least one image and a current approved decision plus approved media state for every image.
- `*.test.mjs`: Worker, authentication, authorization and moderation contract tests.
- `test_schema.py`: SQLite tests for D1-compatible schema invariants.

## Local tests

```sh
node --test workers/classifieds/*.test.mjs
python3 -m unittest discover -s workers/classifieds -p 'test_*.py' -v
```

## Deployment gates still open

Before any public deployment, the project still needs:

1. A selected and verified authentication issuer and deployment secrets.
   The read-only `GET /api/me` route is wired, but no real issuer or keys are
   configured. Any future write/admin routes must independently enforce the
   same trusted identity and consent checks.
2. A private R2 quarantine bucket with server-authorized uploads, byte-level
   image decoding, digest verification, and no public object URLs.
3. A real image moderation provider or staffed human review process, including
   documented accuracy, privacy, retention, data-region, and free-tier limits.
4. Server-only moderation decision writes and audit controls.
5. Provision the first administrator explicitly in the isolated database after identity verification; the allowlist is intentionally not seeded from client input or JWT role claims.
6. Operational monitoring, backups, tested deletion/retention workflows, and an assigned human moderation team for submitted reports.
7. A separate Cloudflare deployment configuration and resource identifiers.

Do not treat Workers AI vision descriptions or object detection as a substitute
for an actual prohibited-content image moderation verdict. Until a trusted
provider returns an explicit approved verdict, the image remains private.

## Safety boundary

Never run these migrations against the storefront Supabase database or any
existing MIX ONE store database. Never deploy this Worker or create Cloudflare
resources without explicit user authorization. The Firebase storefront remains
the existing product baseline and is outside this backend's database scope.
