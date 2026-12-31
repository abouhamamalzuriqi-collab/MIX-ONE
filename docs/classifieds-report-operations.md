# Classifieds report operations (isolated backend)

This runbook applies only to a future, separately provisioned classifieds D1
database. It does not apply to the MIX ONE storefront Supabase database.

## Administrator access

Administrator status is resolved from `classified_admins` in D1 after bearer
token verification, active-profile lookup, and current privacy/terms consent.
A JWT role claim, browser flag, or profile's buyer/seller role never grants
administrator access.

The first administrator must be provisioned manually only after the identity
provider and D1 database have been configured and the operator has independently
verified the account subject. Example SQL for an operator-controlled D1 console:

```sql
INSERT INTO classified_admins (user_id, active, granted_by)
VALUES ('VERIFIED_ACCOUNT_SUBJECT', 1, NULL);
```

Replace the placeholder with the exact verified subject from the configured
identity provider. Do not expose this operation through a public API. Additional
administrators should be granted only by a separately approved, audited
operator process.

## Report API

- `POST /api/reports`: authenticated user submits a report against an active,
  approved listing they do not own. Reasons are allowlisted; payload size and
  details length are bounded; duplicate active reports are rejected; an atomic
  per-account limit of five submissions per UTC hour applies.
- `GET /api/admin/reports?status=open&limit=30`: administrators only. Supported
  status filters: `open`, `triaged`, `resolved`, `dismissed`, and `all`.
- `PATCH /api/admin/reports/{report_id}`: administrators only. Accepts
  `triaged`, `resolved`, or `dismissed` plus a required review reason.
  Closed reports cannot be reopened through this endpoint.

Every status change is written to `classified_report_review_events`. Review
events are append-only; original report evidence is immutable and reports are
not deleted. Closing a report also records the reviewer and resolution reason
on the report row.

## Operational boundary

The API source is not deployed and no D1 resource or identity provider is
configured. No administrator can use these routes until those separate
deployment prerequisites are approved and completed. The public storefront
and its database remain untouched. Human review is still required; a report
does not automatically prove an allegation or remove a listing.
