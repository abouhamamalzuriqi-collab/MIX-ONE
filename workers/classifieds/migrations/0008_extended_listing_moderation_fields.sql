-- Add the seller-editable listing text fields that the moderation contract checks.
-- Apply only to the isolated classifieds D1 database.
-- Never apply this migration to the storefront Supabase database.

ALTER TABLE classified_listings ADD COLUMN subcategory TEXT;
ALTER TABLE classified_listings ADD COLUMN tags_json TEXT NOT NULL DEFAULT '[]'
  CHECK(CASE WHEN json_valid(tags_json) THEN json_type(tags_json) = 'array' ELSE 0 END);
ALTER TABLE classified_listings ADD COLUMN condition TEXT;
ALTER TABLE classified_listings ADD COLUMN unit TEXT;
ALTER TABLE classified_listings ADD COLUMN brand TEXT;
ALTER TABLE classified_listings ADD COLUMN model TEXT;
ALTER TABLE classified_listings ADD COLUMN location TEXT;
ALTER TABLE classified_listings ADD COLUMN delivery_terms TEXT;
ALTER TABLE classified_listings ADD COLUMN payment_terms TEXT;
ALTER TABLE classified_listings ADD COLUMN custom_fields_json TEXT NOT NULL DEFAULT '{}'
  CHECK(CASE WHEN json_valid(custom_fields_json) THEN json_type(custom_fields_json) = 'object' ELSE 0 END);

-- Any seller-editable text change invalidates the previous moderation decision.
CREATE TRIGGER IF NOT EXISTS classified_listing_extended_content_change_rechecks
AFTER UPDATE OF subcategory, tags_json, condition, unit, brand, model, location,
                delivery_terms, payment_terms, custom_fields_json
ON classified_listings
WHEN NEW.subcategory IS NOT OLD.subcategory
  OR NEW.tags_json IS NOT OLD.tags_json
  OR NEW.condition IS NOT OLD.condition
  OR NEW.unit IS NOT OLD.unit
  OR NEW.brand IS NOT OLD.brand
  OR NEW.model IS NOT OLD.model
  OR NEW.location IS NOT OLD.location
  OR NEW.delivery_terms IS NOT OLD.delivery_terms
  OR NEW.payment_terms IS NOT OLD.payment_terms
  OR NEW.custom_fields_json IS NOT OLD.custom_fields_json
BEGIN
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = OLD.content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE id = NEW.id;
END;

-- Seller display-name changes affect the trust context of every owned listing.
CREATE TRIGGER IF NOT EXISTS classified_seller_name_change_rechecks_listings
AFTER UPDATE OF display_name ON classified_profiles
WHEN NEW.display_name IS NOT OLD.display_name
BEGIN
  UPDATE classified_listings
  SET moderation_status = 'pending_review',
      listing_status = 'pending',
      content_version = content_version + 1,
      updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
  WHERE owner_id = NEW.user_id;
END;
