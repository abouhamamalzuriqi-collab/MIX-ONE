-- Tighten the classifieds publication invariants.
-- Apply only after 0001_initial.sql in the isolated classifieds D1 database.

-- A listing cannot be created already public or pre-approved.
CREATE TRIGGER IF NOT EXISTS classified_listing_insert_starts_private
BEFORE INSERT ON classified_listings
WHEN NEW.moderation_status != 'pending_review' OR NEW.listing_status = 'active'
BEGIN
  SELECT RAISE(ABORT, 'new listings must start private and pending review');
END;

-- Editing any public-facing listing field invalidates its previous decision.
CREATE TRIGGER IF NOT EXISTS classified_listing_content_change_rechecks
AFTER UPDATE OF title, description, category, city_code, price, currency, policy_version
ON classified_listings
WHEN NEW.title IS NOT OLD.title
  OR NEW.description IS NOT OLD.description
  OR NEW.category IS NOT OLD.category
  OR NEW.city_code IS NOT OLD.city_code
  OR NEW.price IS NOT OLD.price
  OR NEW.currency IS NOT OLD.currency
  OR NEW.policy_version IS NOT OLD.policy_version
BEGIN
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = OLD.content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE id = NEW.id;
END;

-- A new image always enters quarantine, never as pre-approved media.
CREATE TRIGGER IF NOT EXISTS classified_image_insert_starts_quarantined
BEFORE INSERT ON classified_listing_images
WHEN NEW.media_status != 'quarantined'
BEGIN
  SELECT RAISE(ABORT, 'new images must start in quarantine');
END;

-- Replacing image bytes or metadata invalidates the old image verdict and
-- hides the parent listing until the complete media set is reviewed again.
CREATE TRIGGER IF NOT EXISTS classified_image_change_rechecks
AFTER UPDATE OF object_key, content_sha256, mime_detected, byte_size,
                width, height, sort_order
ON classified_listing_images
WHEN NEW.object_key IS NOT OLD.object_key
  OR NEW.content_sha256 IS NOT OLD.content_sha256
  OR NEW.mime_detected IS NOT OLD.mime_detected
  OR NEW.byte_size IS NOT OLD.byte_size
  OR NEW.width IS NOT OLD.width
  OR NEW.height IS NOT OLD.height
  OR NEW.sort_order IS NOT OLD.sort_order
BEGIN
  UPDATE classified_listing_images
  SET media_status = 'quarantined'
  WHERE id = NEW.id;

  -- If the image was already quarantined, the media-status trigger above
  -- does not fire; invalidate the parent here. Otherwise that trigger already
  -- invalidated it and incremented the version.
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE id = NEW.listing_id AND OLD.media_status = 'quarantined';
END;

-- Approval must have a listing-level approval decision for this exact content
-- version, at least one image, and no image awaiting/rejected review.
CREATE TRIGGER IF NOT EXISTS classified_listing_approval_requires_complete_review
BEFORE UPDATE OF moderation_status, listing_status ON classified_listings
WHEN NEW.moderation_status = 'approved' OR NEW.listing_status = 'active'
BEGIN
  SELECT CASE
    WHEN NEW.moderation_status != 'approved' OR NEW.listing_status != 'active'
      THEN RAISE(ABORT, 'active listings must be approved')
    WHEN NOT EXISTS (
      SELECT 1 FROM classified_moderation_decisions d
      WHERE d.listing_id = NEW.id
        AND d.image_id IS NULL
        AND d.decision = 'approved'
        AND d.content_version = NEW.content_version
    ) THEN RAISE(ABORT, 'current listing approval decision required')
    WHEN NOT EXISTS (
      SELECT 1 FROM classified_listing_images i WHERE i.listing_id = NEW.id
    ) THEN RAISE(ABORT, 'at least one reviewed image required')
    WHEN EXISTS (
      SELECT 1 FROM classified_listing_images i
      WHERE i.listing_id = NEW.id AND i.media_status != 'approved'
    ) THEN RAISE(ABORT, 'all listing images must be approved')
  END;
END;

-- A moderation decision cannot be attached to a stale content version.
CREATE TRIGGER IF NOT EXISTS classified_decision_requires_current_version
BEFORE INSERT ON classified_moderation_decisions
WHEN NOT EXISTS (
  SELECT 1 FROM classified_listings l
  WHERE l.id = NEW.listing_id AND l.content_version = NEW.content_version
)
BEGIN
  SELECT RAISE(ABORT, 'moderation decision content version is stale');
END;

-- Adding or removing a photo changes the media set and invalidates the
-- listing-level approval, even if the remaining photos were approved.
CREATE TRIGGER IF NOT EXISTS classified_image_insert_invalidates_listing
AFTER INSERT ON classified_listing_images
BEGIN
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE id = NEW.listing_id;
END;

CREATE TRIGGER IF NOT EXISTS classified_image_delete_invalidates_listing
AFTER DELETE ON classified_listing_images
BEGIN
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE id = OLD.listing_id;
END;
