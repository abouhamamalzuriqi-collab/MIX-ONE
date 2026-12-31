-- Require an image-specific approval decision before media can leave quarantine.
-- Also invalidate the listing if an image is rejected or withdrawn.

CREATE TRIGGER IF NOT EXISTS classified_image_approval_requires_current_decision
BEFORE UPDATE OF media_status ON classified_listing_images
WHEN NEW.media_status = 'approved' AND OLD.media_status != 'approved'
BEGIN
  SELECT CASE
    WHEN NOT EXISTS (
      SELECT 1
      FROM classified_moderation_decisions d
      JOIN classified_listings l ON l.id = NEW.listing_id
      WHERE d.listing_id = NEW.listing_id
        AND d.image_id = NEW.id
        AND d.decision = 'approved'
        AND d.content_version = l.content_version
    ) THEN RAISE(ABORT, 'current image approval decision required')
  END;
END;

CREATE TRIGGER IF NOT EXISTS classified_image_nonapproval_invalidates_listing
AFTER UPDATE OF media_status ON classified_listing_images
WHEN NEW.media_status != 'approved' AND NEW.media_status IS NOT OLD.media_status
BEGIN
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE id = NEW.listing_id;
END;

-- An image-level decision must refer to an image belonging to the same listing.
CREATE TRIGGER IF NOT EXISTS classified_image_decision_must_match_listing
BEFORE INSERT ON classified_moderation_decisions
WHEN NEW.image_id IS NOT NULL AND NOT EXISTS (
  SELECT 1 FROM classified_listing_images i
  WHERE i.id = NEW.image_id AND i.listing_id = NEW.listing_id
)
BEGIN
  SELECT RAISE(ABORT, 'moderation image does not belong to listing');
END;
