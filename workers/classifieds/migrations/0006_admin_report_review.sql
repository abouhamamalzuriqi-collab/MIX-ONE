-- Trusted administrator allowlist and append-only report review audit.
-- Apply only to the isolated classifieds D1 database.
CREATE TABLE IF NOT EXISTS classified_admins (
  user_id TEXT PRIMARY KEY REFERENCES classified_profiles(user_id),
  active INTEGER NOT NULL DEFAULT 1 CHECK(active IN (0,1)),
  granted_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')),
  granted_by TEXT REFERENCES classified_profiles(user_id)
);

CREATE TABLE IF NOT EXISTS classified_report_review_events (
  id TEXT PRIMARY KEY,
  report_id TEXT NOT NULL REFERENCES classified_reports(id),
  reviewer_id TEXT NOT NULL REFERENCES classified_profiles(user_id),
  from_status TEXT NOT NULL CHECK(from_status IN ('open','triaged','resolved','dismissed')),
  to_status TEXT NOT NULL CHECK(to_status IN ('open','triaged','resolved','dismissed')),
  review_reason TEXT NOT NULL CHECK(length(trim(review_reason)) BETWEEN 3 AND 1000),
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now'))
);

CREATE TRIGGER IF NOT EXISTS classified_report_review_events_no_update
BEFORE UPDATE ON classified_report_review_events
BEGIN
  SELECT RAISE(ABORT, 'report review events are append-only');
END;
CREATE TRIGGER IF NOT EXISTS classified_report_review_events_no_delete
BEFORE DELETE ON classified_report_review_events
BEGIN
  SELECT RAISE(ABORT, 'report review events are append-only');
END;
