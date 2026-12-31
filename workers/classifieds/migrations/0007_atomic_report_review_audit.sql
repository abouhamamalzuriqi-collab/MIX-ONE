-- Make report status transitions and audit-event insertion atomic.
-- Apply only to the isolated classifieds D1 database.
ALTER TABLE classified_reports ADD COLUMN last_reviewed_by TEXT
  REFERENCES classified_profiles(user_id);
ALTER TABLE classified_reports ADD COLUMN last_review_reason TEXT;

CREATE TRIGGER IF NOT EXISTS classified_report_status_change_audit
AFTER UPDATE OF status ON classified_reports
WHEN NEW.status IS NOT OLD.status
BEGIN
  SELECT CASE
    WHEN NEW.last_reviewed_by IS NULL
      OR length(trim(COALESCE(NEW.last_review_reason, ''))) < 3
      OR length(trim(COALESCE(NEW.last_review_reason, ''))) > 1000
    THEN RAISE(ABORT, 'report status change requires reviewer and reason')
  END;
  INSERT INTO classified_report_review_events
    (id, report_id, reviewer_id, from_status, to_status, review_reason)
  VALUES (
    lower(hex(randomblob(16))),
    NEW.id,
    NEW.last_reviewed_by,
    OLD.status,
    NEW.status,
    trim(NEW.last_review_reason)
  );
END;
