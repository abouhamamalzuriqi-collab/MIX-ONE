-- Publication requires at least one image, every image to be in the approved
-- storage state, and a current image-specific approval decision.
DROP TRIGGER IF EXISTS classified_listing_approval_requires_each_image_decision;

CREATE TRIGGER classified_listing_approval_requires_each_image_decision
BEFORE UPDATE OF moderation_status, listing_status ON classified_listings
WHEN NEW.moderation_status = 'approved' OR NEW.listing_status = 'active'
BEGIN
  SELECT CASE
    WHEN NOT EXISTS (
      SELECT 1 FROM classified_listing_images i
      WHERE i.listing_id = NEW.id
    ) THEN RAISE(ABORT, 'at least one approved image is required')
    WHEN EXISTS (
      SELECT 1
      FROM classified_listing_images i
      WHERE i.listing_id = NEW.id
        AND (
          i.media_status != 'approved'
          OR NOT EXISTS (
            SELECT 1
            FROM classified_moderation_decisions d
            WHERE d.listing_id = NEW.id
              AND d.image_id = i.id
              AND d.decision = 'approved'
              AND d.content_version = NEW.content_version
          )
        )
    ) THEN RAISE(ABORT, 'current approved decision and media state required for every image')
  END;
END;
