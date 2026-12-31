-- MIX ONE classifieds-only D1 schema.
-- Apply only to a newly created, isolated D1 database. Never run against
-- storefront Supabase or any existing MIX ONE store database.

PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS classified_profiles (
  user_id TEXT PRIMARY KEY,
  display_name TEXT NOT NULL CHECK(length(display_name) BETWEEN 1 AND 100),
  phone TEXT,
  role TEXT NOT NULL DEFAULT 'buyer' CHECK(role IN ('buyer','seller','both')),
  status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','blocked','closed')),
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now'))
);

CREATE TABLE IF NOT EXISTS classified_consents (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES classified_profiles(user_id) ON DELETE CASCADE,
  policy_type TEXT NOT NULL CHECK(policy_type IN ('privacy','terms')),
  policy_version TEXT NOT NULL CHECK(length(policy_version) BETWEEN 1 AND 40),
  accepted_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  UNIQUE(user_id, policy_type, policy_version)
);

CREATE TABLE IF NOT EXISTS classified_listings (
  id TEXT PRIMARY KEY,
  owner_id TEXT NOT NULL REFERENCES classified_profiles(user_id),
  title TEXT NOT NULL CHECK(length(title) BETWEEN 3 AND 140),
  description TEXT NOT NULL CHECK(length(description) BETWEEN 5 AND 5000),
  category TEXT NOT NULL CHECK(length(category) BETWEEN 1 AND 80),
  city_code TEXT NOT NULL CHECK(length(city_code) BETWEEN 1 AND 40),
  price REAL CHECK(price IS NULL OR price >= 0),
  currency TEXT NOT NULL DEFAULT 'YER' CHECK(currency = 'YER'),
  listing_status TEXT NOT NULL DEFAULT 'pending'
    CHECK(listing_status IN ('draft','pending','active','paused','sold','removed')),
  moderation_status TEXT NOT NULL DEFAULT 'pending_review'
    CHECK(moderation_status IN ('pending_review','review_required','approved','rejected','removed')),
  content_version INTEGER NOT NULL DEFAULT 1 CHECK(content_version > 0),
  policy_version TEXT NOT NULL,
  submitted_at TEXT,
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now'))
);

CREATE TABLE IF NOT EXISTS classified_listing_images (
  id TEXT PRIMARY KEY,
  listing_id TEXT NOT NULL REFERENCES classified_listings(id) ON DELETE CASCADE,
  owner_id TEXT NOT NULL REFERENCES classified_profiles(user_id),
  object_key TEXT NOT NULL UNIQUE,
  sort_order INTEGER NOT NULL DEFAULT 0 CHECK(sort_order BETWEEN 0 AND 4),
  media_status TEXT NOT NULL DEFAULT 'quarantined'
    CHECK(media_status IN ('quarantined','approved','rejected','removed')),
  content_sha256 TEXT,
  mime_detected TEXT,
  byte_size INTEGER CHECK(byte_size IS NULL OR byte_size BETWEEN 1 AND 12582912),
  width INTEGER,
  height INTEGER,
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  UNIQUE(listing_id, sort_order)
);

CREATE TABLE IF NOT EXISTS classified_moderation_decisions (
  id TEXT PRIMARY KEY,
  listing_id TEXT NOT NULL REFERENCES classified_listings(id) ON DELETE CASCADE,
  image_id TEXT REFERENCES classified_listing_images(id) ON DELETE SET NULL,
  decision TEXT NOT NULL CHECK(decision IN ('approved','rejected','review_required')),
  policy_code TEXT NOT NULL,
  policy_version TEXT NOT NULL,
  decision_source TEXT NOT NULL CHECK(decision_source IN ('server_rule','provider','human')),
  provider_reference TEXT,
  reviewer_id TEXT REFERENCES classified_profiles(user_id),
  reason_code TEXT NOT NULL,
  content_version INTEGER NOT NULL CHECK(content_version > 0),
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now'))
);

CREATE TABLE IF NOT EXISTS classified_reports (
  id TEXT PRIMARY KEY,
  listing_id TEXT NOT NULL REFERENCES classified_listings(id) ON DELETE CASCADE,
  reporter_id TEXT REFERENCES classified_profiles(user_id),
  reason_code TEXT NOT NULL,
  details TEXT CHECK(details IS NULL OR length(details) <= 1500),
  status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','triaged','resolved','dismissed')),
  resolution_reason TEXT,
  resolved_by TEXT REFERENCES classified_profiles(user_id),
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now'))
);

CREATE TABLE IF NOT EXISTS classified_favorites (
  user_id TEXT NOT NULL REFERENCES classified_profiles(user_id) ON DELETE CASCADE,
  listing_id TEXT NOT NULL REFERENCES classified_listings(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  PRIMARY KEY(user_id, listing_id)
);

CREATE INDEX IF NOT EXISTS idx_classified_public_listings
  ON classified_listings(listing_status, moderation_status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_classified_owner_listings
  ON classified_listings(owner_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_classified_images_listing
  ON classified_listing_images(listing_id, media_status);
CREATE INDEX IF NOT EXISTS idx_classified_reports_status
  ON classified_reports(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_classified_decisions_listing
  ON classified_moderation_decisions(listing_id, created_at DESC);

-- Moderation decisions are an audit trail: corrections append a new decision.
CREATE TRIGGER IF NOT EXISTS classified_decisions_no_update
BEFORE UPDATE ON classified_moderation_decisions
BEGIN
  SELECT RAISE(ABORT, 'moderation decisions are append-only');
END;

CREATE TRIGGER IF NOT EXISTS classified_decisions_no_delete
BEFORE DELETE ON classified_moderation_decisions
BEGIN
  SELECT RAISE(ABORT, 'moderation decisions are append-only');
END;

-- The schema intentionally has no public object URL and no client-controlled
-- approval endpoint. R2 bucket access and trusted authorization remain
-- deployment gates; schema creation alone does not provide either.
