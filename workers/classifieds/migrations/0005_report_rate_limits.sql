-- Atomic per-account report intake rate limit for isolated classifieds D1.
-- Five report submissions per account per UTC hour; failed/duplicate attempts
-- may consume a slot by design to make abuse harder.
CREATE TABLE IF NOT EXISTS classified_report_rate_limits (
  reporter_id TEXT NOT NULL REFERENCES classified_profiles(user_id) ON DELETE CASCADE,
  window_start INTEGER NOT NULL,
  request_count INTEGER NOT NULL DEFAULT 0 CHECK(request_count BETWEEN 1 AND 5),
  PRIMARY KEY(reporter_id, window_start)
);
