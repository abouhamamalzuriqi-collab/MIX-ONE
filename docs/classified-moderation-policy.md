# MIX ONE Classifieds — Moderation policy and review contract

Status: design specification only. This document does not activate a moderation service or change any database.

## 1. Publication rule

A listing is private by default. A seller submission is never public until the server has reviewed every text field and every image and assigned an explicit `approved` decision. Missing, failed, timed-out, or unavailable checks must fail closed: keep the listing hidden in `pending_review` or `review_required`, never publish it as a fallback.

The same rule applies to edits, renewals that change content, and image replacement. When content changes, revoke the previous approval immediately and hide the changed listing until the new review finishes.

## 2. Fields in scope

Review all of the following as one listing submission:

- Title and description.
- Main category, subcategory, and seller-entered labels/tags.
- Price and any free-text unit or condition fields.
- Every uploaded image, not only the cover image.
- Image OCR text when an approved and privacy-reviewed OCR capability is available.
- Any future seller-provided video, audio, document, or external link before enabling that media type.

Do not treat file names, declared MIME types, extensions, or client-supplied moderation flags as evidence that media is safe.

## 3. Policy taxonomy

Use versioned policy codes so decisions can be audited and changed without relying on hard-coded UI strings.

- `PROHIBITED_GOODS`: illegal or prohibited goods, weapons, explosives, controlled drugs, toxins, stolen goods, counterfeit documents or goods, and other items prohibited by applicable platform rules.
- `PROHIBITED_SERVICES`: illegal services, exploitation, trafficking, fraud, scams, and services facilitating harm.
- `SEXUAL_OR_EXPLOITATIVE_CONTENT`: explicit sexual material, sexual services, non-consensual intimate imagery, and any sexual content involving or appearing to involve minors. Suspected child sexual exploitation material must be blocked from display and escalated through the legally appropriate safety process; do not expose it to ordinary moderators or retain unnecessary copies.
- `OBSCENE_OR_HARASSING_CONTENT`: obscene descriptions, targeted abuse, threats, hateful slurs, harassment, and degrading content.
- `FRAUD_OR_DECEPTION`: impersonation, phishing, misleading claims, fake offers, requests for credentials, and suspicious payment instructions.
- `DANGEROUS_OR_UNSAFE`: content promoting unsafe use, dangerous substances, or harmful activity.
- `PRIVACY_VIOLATION`: personal data, identity documents, private contact details, or intimate information posted without a legitimate basis or consent.
- `SPAM_OR_MANIPULATION`: repeated spam, keyword stuffing, deceptive links, and attempts to evade moderation.

The policy owner must maintain a jurisdiction-aware allow/deny catalogue for goods and services. A category not yet reviewed must not be assumed safe.

## 4. Text analysis

Normalize Arabic and Unicode before matching: compatibility normalization, Arabic diacritics and tatweel removal, alef variants, alif maqsura/ya and ta marbuta normalization, Arabic/Persian digit normalization, zero-width and directional formatting removal, punctuation normalization, and whitespace collapsing.

Use token/phrase-aware matching and contextual review rather than broad substring matching alone. Include common spacing and punctuation obfuscations. Keep the original text unchanged for authorized review and audit; use normalized copies only for detection.

Keyword matching is a screening layer, not proof of legality or a complete classifier. High-confidence prohibited terms can trigger automatic rejection. Ambiguous wording must be held for review, not silently approved.

## 5. Image and media analysis

The backend must decode and inspect the actual media bytes. Validate file size, dimensions, supported formats, and decoding success before analysis. Reject malformed files and active content formats such as SVG/HTML unless a separately reviewed safe pipeline is introduced.

Every image must pass image-content moderation before it can be served publicly. Detect policy-relevant visual content and, where supported, text embedded in images. A clean title does not make an unsafe image acceptable, and a clean image does not make prohibited text acceptable.

If the image analysis provider is unavailable, errors, returns an indeterminate result, or cannot inspect an image, keep the entire listing hidden and route it to review. Never display an unchecked image from a public bucket.

## 6. Decision states and transitions

Server-owned states:

- `pending_review`: received; not publicly readable.
- `review_required`: automated checks inconclusive or unavailable; restricted staff review only.
- `approved`: all required checks passed; public listing access may be granted if the listing is otherwise active.
- `rejected`: a policy violation was confirmed; never publicly readable.
- `removed`: previously approved content was removed by an authorized moderator or policy process.

Only trusted server functions may change moderation state. A client must never be able to set `approved`, change a moderation reason, or upload directly into a publicly readable location.

## 7. Safe publication and storage

Keep uploaded media private or quarantined until approval. Public listing queries and image delivery must be constrained to approved, active listings and their approved images. Storage authorization must independently enforce the same condition; hiding a card in the frontend is not access control.

Do not return rejected content, private image URLs, internal model scores, or reviewer notes to public clients. Do not put service-role keys or provider secrets in browser code.

## 8. Editing, appeal, and audit

Any edit to a reviewed field or any image replacement invalidates the prior approval and starts a new review. Preserve the previous decision in a restricted audit record.

Store policy version, rule code, decision source, timestamps, and a concise moderator reason. Minimize retention of raw media and sensitive review data. Provide a controlled appeal/re-review path for sellers, without revealing evasion-sensitive detection details.

## 9. Human review and escalation

Only authorized moderators may see `review_required` submissions. Give reviewers the policy code and the relevant field/media item, not unrestricted access to unrelated account data. Require a reason for overrides and record who made the decision.

Suspected exploitation or imminent harm must follow a separately approved escalation procedure. Do not build automated public exposure or ordinary support workflows around such material.

## 10. Provider selection and cost gate

No provider is selected by this specification. Before integration, verify privacy terms, data retention, processing region, accuracy and known limitations, supported Arabic coverage, image limits, abuse handling, and free-tier quotas. Confirm that no automatic billing or paid upgrade can occur. Any paid or usage-billed provider requires the user's explicit approval first.

## 11. Acceptance tests

The backend implementation is not complete until tests prove:

1. Anonymous users cannot create or approve listings.
2. Sellers cannot read another seller's private or pending listing.
3. Public users can read only approved and active listings.
4. Every image must pass review; one failed or unchecked image blocks publication.
5. Provider timeout/error/indeterminate response fails closed.
6. Edits and image replacement revoke previous approval immediately.
7. Clients cannot write moderation states, reason codes, reviewer notes, or audit rows.
8. Rejected and pending images cannot be fetched from storage using guessed object keys.
9. Arabic diacritics, letter variants, zero-width characters, directional marks, spacing, punctuation, and Arabic/Persian digits cannot trivially bypass text screening.
10. A normal safe listing is not rejected solely because a prohibited token appears as an unrelated substring.
11. Moderator overrides are authenticated, authorized, reasoned, and audited.
12. No test or migration modifies storefront tables, policies, triggers, functions, or data.

## 12. Current limitation

The published prototype uses browser localStorage and client-side text screening. It has no shared server-side classifieds backend and no image-content moderation. This specification is a blueprint only; it must not be presented as an active enforcement feature.
