-- Keep each media object bound permanently to its original listing and owner.
-- A moved image could otherwise retain an approval verdict issued for another
-- listing. The publication guard also verifies a current image-level decision
-- for every image, not merely a mutable media_status flag.

CREATE TRIGGER IF NOT EXISTS classified_image_binding_is_immutable
BEFORE UPDATE OF id, listing_id, owner_id ON classified_listing_images
WHEN NEW.id IS NOT OLD.id
  OR NEW.listing_id IS NOT OLD.listing_id
  OR NEW.owner_id IS NOT OLD.owner_id
BEGIN
  SELECT RAISE(ABORT, 'image identity, listing and owner are immutable');
END;

CREATE TRIGGER IF NOT EXISTS classified_listing_approval_requires_each_image_decision
BEFORE UPDATE OF moderation_status, listing_status ON classified_listings
WHEN NEW.moderation_status = 'approved' OR NEW.listing_status = 'active'
BEGIN
  SELECT CASE
    WHEN EXISTS (
      SELECT 1
      FROM classified_listing_images i
      WHERE i.listing_id = NEW.id
        AND NOT EXISTS (
          SELECT 1
          FROM classified_moderation_decisions d
          WHERE d.listing_id = NEW.id
            AND d.image_id = i.id
            AND d.decision = 'approved'
            AND d.content_version = NEW.content_version
        )
    ) THEN RAISE(ABORT, 'current approval decision required for every image')
  END;
END;
