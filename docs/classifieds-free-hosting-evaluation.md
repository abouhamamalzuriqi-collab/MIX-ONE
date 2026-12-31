# MIX ONE Classifieds — free hosting evaluation

Evaluation date: 2026-12-31

Status: research only. No Cloudflare account was accessed, no service was created, and no deployment or billing setting was changed.

## Decision

Cloudflare Workers + D1 + R2 is a plausible **free-tier candidate** for an isolated classifieds API, metadata database, and private image quarantine. It is not yet approved or deployed. The user's Cloudflare account availability, account plan, data location/retention requirements, and operational access must be verified before implementation.

This stack does **not** by itself solve image-content moderation. Do not publish an ad or image until a real moderation decision is produced by a trusted server-side path.

## Official free-tier limits checked on 2026-12-31

- Workers Free: 100,000 requests/day and 10 ms CPU time per HTTP request. CPU-heavy image decoding or custom image analysis is not suitable for this limit.
- D1 Free: 5 million rows read/day, 100,000 rows written/day, 5 GB total account storage, up to 10 databases, and 500 MB maximum size per database. Daily quota exhaustion causes queries to fail; it must never cause publication to fail open.
- R2 Standard Free tier: 10 GB-month storage, 1 million Class A operations/month, 10 million Class B operations/month, and free internet egress. Usage above the included tier can be billable.
- Workers AI Free allocation: 10,000 Neurons/day. Exceeding the free allocation requires a paid plan; model and rate limits still apply.

Official references:
- Workers pricing and limits: https://developers.cloudflare.com/workers/platform/pricing/ and https://developers.cloudflare.com/workers/platform/limits/
- D1 pricing and limits: https://developers.cloudflare.com/d1/platform/pricing/ and https://developers.cloudflare.com/d1/platform/limits/
- R2 pricing: https://developers.cloudflare.com/r2/pricing/
- Workers AI pricing and data usage: https://developers.cloudflare.com/workers-ai/platform/pricing/ and https://developers.cloudflare.com/workers-ai/platform/data-usage/

## Image moderation gap

Workers AI provides vision-capable models and a free daily inference allocation, but the reviewed official material does not establish a dedicated, validated NSFW/prohibited-image moderation classifier with adequate coverage for this marketplace's policy and Arabic/Yemen context.

Image captioning, object detection, or a general vision model must not be represented as a reliable prohibited-content detector without a documented evaluation dataset, false-negative/false-positive measurements, and an approved escalation policy. A model outage, quota exhaustion, timeout, or uncertain answer must leave the image private and the listing unpublished.

No external image-moderation provider is selected. Before selection, verify privacy terms, data processing/retention, processing region, model performance, prohibited-category coverage, and a genuinely no-cost quota. Do not send user images to an external provider before this review and approval.

## Proposed isolated deployment shape (not implemented)

- Static client remains on Firebase Hosting.
- Cloudflare Worker provides authenticated listing/report APIs and owns all authorization and moderation state transitions.
- D1 stores classifieds-only profiles, consents, listings, image metadata, moderation decisions, reports, and favorites.
- R2 stores uploaded media in a private quarantine bucket. Public image delivery is denied until a server-owned approved state is recorded.
- Worker secrets stay in server-side bindings; never put privileged tokens in browser code.
- Every listing submission/edit and every image replacement revokes prior approval and returns the listing to private pending review.
- Public reads expose only listings with approved text, every image approved, and active listing status.
- Human review is required for uncertain content until an adequately evaluated image classifier is approved.

## Preconditions before implementation

1. User confirms that an existing Cloudflare account can be used and that the account dashboard shows Workers Free. This document does not infer account ownership or current account plan.
2. Verify that D1 and R2 are enabled without adding a paid subscription or payment method.
3. Set conservative usage monitoring and ensure no automatic paid upgrade/add-on is enabled.
4. Agree on privacy/retention and region requirements for uploaded photos.
5. Choose and evaluate an image moderation path. Until then, do not claim full automatic image moderation.
6. Build and test the Worker, D1 schema, R2 private access, auth, rate limits, moderation state machine, and failure-closed behavior locally before deploying.
7. Deploy only to the isolated classifieds environment after explicit user approval. Never connect to or migrate the storefront Supabase project.

## Non-goals and safety

- Do not use the live MIX ONE storefront Supabase project or its customer/order/product/inventory data.
- Do not restore or modify the inactive legacy Supabase project.
- Do not create a Supabase project, database branch, paid service, or billing upgrade.
- Do not switch Firebase Hosting from Spark to Blaze.
- Do not deploy this candidate merely because its advertised quotas are free; usage above free allocations may incur charges depending on the service.
- Keep the current prototype clearly labelled as local demo data until the isolated backend is deployed and verified.
