# MIX ONE Classifieds — frontend integration contract

This contract is for the separate classifieds product only. It must never be
connected to the existing storefront Supabase project or storefront customer
accounts.

## Current integration state

- The browser UI in `index.html` is a local preview. Accounts, listings,
  favourites and reports are stored in that browser's `localStorage`.
- The isolated Worker source in `workers/classifieds/` is not deployed and has
  no configured database, identity issuer, signing keys, or media bucket.
- Do not add a production API URL to the preview until the Worker and its
  dependencies have been deliberately provisioned and verified.
- Do not silently fall back to local demo data when a configured API fails.

## API contract already implemented in the isolated Worker

| Method | Path | Purpose | Current state |
|---|---|---|---|
| GET | `/health` | Service health | Source only; not deployed |
| GET | `/api/listings?limit=24` | Public approved listings | Source only; requires configured D1 |
| GET | `/api/listings/{id}` | One approved listing | Source only; requires configured D1 |
| GET | `/api/me` | Verified account and server-resolved permissions | Source only; identity provider not configured |
| POST | `/api/reports` | Submit a report | Source only; requires verified identity and D1 |
| GET | `/api/admin/reports` | Admin report queue | Source only; requires active DB allowlist entry |
| PATCH | `/api/admin/reports/{id}` | Review/close a report | Source only; requires active DB allowlist entry |
| POST/PATCH/DELETE | Listing routes | Create/edit/delete listings | Deliberately disabled; returns `503 publishing_disabled` |

## Public listing response

The list endpoint returns `{ "listings": [...] }`; the detail endpoint
returns `{ "listing": {...} }`. Public SQL exposes only listings that are
active, have a current listing-level approval, have at least one image, and
have every image approved. Database errors return unavailable; they must not
cause the client to display local demo listings as if they were public data.

## Report request

Send an authenticated JSON request with a verified bearer token:

```json
{
  "listingId": "server-issued-listing-id",
  "reasonCode": "fraud_or_scam",
  "details": "Optional explanation"
}
```

Allowed reason codes: `prohibited_item`, `fraud_or_scam`, `counterfeit`,
`misleading`, `inappropriate_content`, `wrong_category`, `spam`, `other`.
The server rejects self-reports, unapproved listings, duplicate active reports,
and more than five reports per account per UTC hour.

## Required client behavior before integration

1. Keep demo mode visibly labelled as local-only.
2. Add a distinct API mode only after deployment configuration is verified.
3. In API mode, obtain and attach bearer tokens through the selected identity
   provider; never trust a client-supplied role or admin flag.
4. Treat `401` as a sign-in requirement, `403` as denied access, `409` as a
   conflict, `429` as rate limiting, and `503` as unavailable. Do not retry
   writes blindly.
5. Do not expose a create/edit/publish UI until the corresponding server route,
   private media upload, moderation decisions, and audit trail are implemented.
6. A successful local save is never proof that an ad is published or visible
   to another user.

## Release gates

- [ ] Select an identity provider after checking availability, privacy, and cost.
- [ ] Configure issuer/audience and signing-key verification.
- [ ] Provision isolated classifieds D1 and apply migrations only there.
- [ ] Provision private image quarantine storage and verified upload handling.
- [ ] Integrate a real image moderation verdict or staffed review process.
- [ ] Add server-side listing create/edit/delete with fail-closed moderation.
- [ ] Connect and test the first administrator allowlist entry.
- [ ] Add operational monitoring, backup/restore, retention and deletion runbooks.
- [ ] Run end-to-end tests against the isolated deployment.
- [ ] Review the preview and approve deployment separately.

No item above authorizes creating a cloud resource, enabling billing, deploying
the Worker, or changing the live storefront. Those actions require separate
explicit approval.
