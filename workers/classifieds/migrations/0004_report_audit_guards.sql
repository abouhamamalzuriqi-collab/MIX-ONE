-- Harden report intake and preserve submitted evidence.
-- Apply only to the isolated classifieds D1 database after migrations 0001-0003.

-- One active report per signed-in reporter and listing prevents repeat spam
-- while still allowing a new report after a prior report is closed.
CREATE UNIQUE INDEX IF NOT EXISTS idx_classified_reports_one_active_per_reporter
ON classified_reports(listing_id, reporter_id)
WHERE reporter_id IS NOT NULL AND status IN ('open', 'triaged');

-- The submitted report is evidence: its target, reporter and original content
-- cannot be rewritten after submission. Only workflow/resolution fields change.
CREATE TRIGGER IF NOT EXISTS classified_report_evidence_immutable
BEFORE UPDATE OF listing_id, reporter_id, reason_code, details, created_at
ON classified_reports
WHEN NEW.listing_id IS NOT OLD.listing_id
  OR NEW.reporter_id IS NOT OLD.reporter_id
  OR NEW.reason_code IS NOT OLD.reason_code
  OR NEW.details IS NOT OLD.details
  OR NEW.created_at IS NOT OLD.created_at
BEGIN
  SELECT RAISE(ABORT, 'submitted report evidence is immutable');
END;

-- Keep the report audit trail; close or dismiss instead of deleting.
CREATE TRIGGER IF NOT EXISTS classified_reports_no_delete
BEFORE DELETE ON classified_reports
BEGIN
  SELECT RAISE(ABORT, 'reports are retained as an audit trail');
END;

-- A report cannot be closed without an accountable reviewer and explanation.
CREATE TRIGGER IF NOT EXISTS classified_report_resolution_requires_reviewer
BEFORE UPDATE OF status, resolved_by, resolution_reason ON classified_reports
WHEN NEW.status IN ('resolved', 'dismissed')
 AND (NEW.resolved_by IS NULL OR length(trim(COALESCE(NEW.resolution_reason, ''))) = 0)
BEGIN
  SELECT RAISE(ABORT, 'report resolution requires reviewer and reason');
END;
