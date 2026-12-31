import pathlib
import sqlite3
import unittest

ROOT = pathlib.Path(__file__).parent


class ClassifiedsSchemaTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.execute("PRAGMA foreign_keys = ON")
        for migration in sorted((ROOT / "migrations").glob("*.sql")):
            self.db.executescript(migration.read_text(encoding="utf-8"))
        self.db.execute(
            "INSERT INTO classified_profiles(user_id, display_name) VALUES('u1', 'Seller')"
        )
        self.db.execute(
            """INSERT INTO classified_listings
               (id, owner_id, title, description, category, city_code, policy_version)
               VALUES('listing-000000000001', 'u1', 'Phone for sale',
                      'Good working condition', 'electronics', 'sanaa', 'v1')"""
        )
        self.db.commit()

    def tearDown(self):
        self.db.close()

    def add_image(self, image_id="image-000000000001", object_key="quarantine/a"):
        sort_order = self.db.execute(
            "SELECT COALESCE(MAX(sort_order) + 1, 0) "
            "FROM classified_listing_images WHERE listing_id=?",
            ("listing-000000000001",),
        ).fetchone()[0]
        self.db.execute(
            """INSERT INTO classified_listing_images
               (id, listing_id, owner_id, object_key, sort_order)
               VALUES(?, 'listing-000000000001', 'u1', ?, ?)""",
            (image_id, object_key, sort_order),
        )
        self.db.commit()

    def approve_current_media_and_listing(self):
        version = self.db.execute(
            "SELECT content_version FROM classified_listings WHERE id=?",
            ("listing-000000000001",),
        ).fetchone()[0]
        self.db.execute(
            """INSERT INTO classified_moderation_decisions
               (id, listing_id, image_id, decision, policy_code, policy_version,
                decision_source, reason_code, content_version)
               VALUES('decision-image-000000000001', 'listing-000000000001',
                      'image-000000000001', 'approved', 'image-check', 'v1',
                      'human', 'image_passed', ?)""",
            (version,),
        )
        self.db.execute(
            "UPDATE classified_listing_images SET media_status='approved' WHERE listing_id=?",
            ("listing-000000000001",),
        )
        self.db.execute(
            """INSERT INTO classified_moderation_decisions
               (id, listing_id, decision, policy_code, policy_version,
                decision_source, reason_code, content_version)
               VALUES('decision-listing-000000000001', 'listing-000000000001', 'approved',
                      'baseline', 'v1', 'human', 'review_passed', ?)""",
            (version,),
        )
        self.db.execute(
            """UPDATE classified_listings
               SET moderation_status='approved', listing_status='active'
               WHERE id='listing-000000000001'"""
        )
        self.db.commit()


    def test_extended_seller_text_edit_invalidates_listing_approval(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.db.execute(
            """UPDATE classified_listings
               SET brand='Changed brand', tags_json='["updated"]',
                   custom_fields_json='{"color":"blue"}'
               WHERE id='listing-000000000001'"""
        )
        status, listing_status, version = self.db.execute(
            "SELECT moderation_status, listing_status, content_version "
            "FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status, version),
                         ("pending_review", "pending", 3))

    def test_seller_display_name_edit_invalidates_owned_listing_approvals(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.db.execute(
            "UPDATE classified_profiles SET display_name='Changed seller' WHERE user_id='u1'"
        )
        status, listing_status, version = self.db.execute(
            "SELECT moderation_status, listing_status, content_version "
            "FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status, version),
                         ("pending_review", "pending", 3))

    def test_extended_listing_json_fields_must_have_expected_shapes(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listings SET tags_json='not-json' "
                "WHERE id='listing-000000000001'"
            )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listings SET custom_fields_json='[]' "
                "WHERE id='listing-000000000001'"
            )

    def test_new_listing_cannot_start_public_or_approved(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """INSERT INTO classified_listings
                   (id, owner_id, title, description, category, city_code,
                    policy_version, moderation_status, listing_status)
                   VALUES('listing-000000000002','u1','Bad','Bad','other','sanaa',
                          'v1','approved','active')"""
            )

    def test_new_image_must_start_in_quarantine(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """INSERT INTO classified_listing_images
                   (id, listing_id, owner_id, object_key, media_status)
                   VALUES('image-000000000002','listing-000000000001','u1',
                          'public/a','approved')"""
            )

    def test_listing_edit_invalidates_approval_and_increments_version(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.db.execute(
            "UPDATE classified_listings SET title='Changed title' WHERE id=?",
            ("listing-000000000001",),
        )
        status, listing_status, version = self.db.execute(
            "SELECT moderation_status, listing_status, content_version "
            "FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status, version), ("pending_review", "pending", 3))

    def test_adding_photo_invalidates_listing_approval(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.add_image("image-000000000002", "quarantine/b")
        status, listing_status = self.db.execute(
            "SELECT moderation_status, listing_status FROM classified_listings "
            "WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status), ("pending_review", "pending"))

    def test_removing_photo_invalidates_listing_approval(self):
        self.add_image()
        self.approve_current_media_and_listing()
        # Keep the image row as an audit reference; removal is a soft state
        # transition because moderation decisions are append-only.
        self.db.execute(
            """UPDATE classified_listing_images SET media_status='removed'
               WHERE id='image-000000000001'"""
        )
        status, listing_status, version = self.db.execute(
            "SELECT moderation_status, listing_status, content_version "
            "FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status, version), ("pending_review", "pending", 3))

    def test_replacing_photo_bytes_quarantines_it_and_rechecks_listing(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.db.execute(
            """UPDATE classified_listing_images
               SET object_key='quarantine/replaced'
               WHERE id='image-000000000001'"""
        )
        media_status = self.db.execute(
            "SELECT media_status FROM classified_listing_images "
            "WHERE id='image-000000000001'"
        ).fetchone()[0]
        listing_status, review_status = self.db.execute(
            "SELECT listing_status, moderation_status FROM classified_listings "
            "WHERE id='listing-000000000001'"
        ).fetchone()
        version = self.db.execute(
            "SELECT content_version FROM classified_listings "
            "WHERE id='listing-000000000001'"
        ).fetchone()[0]
        self.assertEqual(media_status, "quarantined")
        self.assertEqual((listing_status, review_status), ("pending", "pending_review"))
        self.assertEqual(version, 3)

    def test_publication_requires_current_decision_and_all_approved_images(self):
        self.add_image()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """UPDATE classified_listings
                   SET moderation_status='approved', listing_status='active'
                   WHERE id='listing-000000000001'"""
            )

    def test_moderation_decisions_are_append_only(self):
        self.add_image()
        version = self.db.execute(
            "SELECT content_version FROM classified_listings WHERE id=?",
            ("listing-000000000001",),
        ).fetchone()[0]
        self.db.execute(
            """INSERT INTO classified_moderation_decisions
               (id, listing_id, decision, policy_code, policy_version,
                decision_source, reason_code, content_version)
               VALUES('decision-000000000002','listing-000000000001','review_required',
                      'baseline','v1','server_rule','needs_review',?)""",
            (version,),
        )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "DELETE FROM classified_moderation_decisions WHERE id=?",
                ("decision-000000000002",),
            )


    def test_image_cannot_be_approved_without_current_image_decision(self):
        self.add_image()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """UPDATE classified_listing_images SET media_status='approved'
                   WHERE id='image-000000000001'"""
            )

    def test_rejecting_an_approved_image_invalidates_the_listing(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.db.execute(
            """INSERT INTO classified_moderation_decisions
               (id, listing_id, image_id, decision, policy_code, policy_version,
                decision_source, reason_code, content_version)
               SELECT 'decision-image-reject-0001', l.id, i.id, 'rejected',
                      'image-check', 'v1', 'human', 'image_rejected', l.content_version
               FROM classified_listings l
               JOIN classified_listing_images i ON i.listing_id=l.id
               WHERE l.id='listing-000000000001'"""
        )
        self.db.execute(
            """UPDATE classified_listing_images SET media_status='rejected'
               WHERE id='image-000000000001'"""
        )
        status, listing_status, version = self.db.execute(
            "SELECT moderation_status, listing_status, content_version "
            "FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status, version), ("pending_review", "pending", 3))



    def test_image_listing_and_owner_binding_cannot_be_changed(self):
        self.add_image()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listing_images SET listing_id='listing-000000000002' "
                "WHERE id='image-000000000001'"
            )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listing_images SET owner_id='u2' "
                "WHERE id='image-000000000001'"
            )

    def test_listing_publication_requires_current_approval_for_each_image(self):
        self.add_image()
        version = self.db.execute(
            "SELECT content_version FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()[0]
        # An image decision for a different image must not satisfy this listing.
        self.db.execute(
            """INSERT INTO classified_moderation_decisions
               (id, listing_id, decision, policy_code, policy_version,
                decision_source, reason_code, content_version)
               VALUES('decision-listing-only-0001','listing-000000000001','approved',
                      'baseline','v1','human','listing_passed',?)""",
            (version,),
        )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listings SET moderation_status='approved', "
                "listing_status='active' WHERE id='listing-000000000001'"
            )

    def test_access_profile_query_matches_real_schema(self):
        self.db.execute(
            "INSERT INTO classified_profiles(user_id, display_name, role, status) "
            "VALUES('u2', 'Buyer Two', 'buyer', 'active')"
        )
        profile = self.db.execute(
            "SELECT user_id, display_name, role, status "
            "FROM classified_profiles WHERE user_id = ? LIMIT 1",
            ("u2",),
        ).fetchone()
        self.assertEqual(profile, ("u2", "Buyer Two", "buyer", "active"))

    def test_access_requires_both_current_policy_consents(self):
        self.db.execute(
            "INSERT INTO classified_consents(id, user_id, policy_type, policy_version) "
            "VALUES('consent-p1', 'u1', 'privacy', 'privacy-v1')"
        )
        self.db.execute(
            "INSERT INTO classified_consents(id, user_id, policy_type, policy_version) "
            "VALUES('consent-t1', 'u1', 'terms', 'terms-v1')"
        )
        rows = self.db.execute(
            """SELECT policy_type, policy_version
               FROM classified_consents
               WHERE user_id = ?
                 AND ((policy_type = 'privacy' AND policy_version = ?)
                   OR (policy_type = 'terms' AND policy_version = ?))""",
            ("u1", "privacy-v1", "terms-v1"),
        ).fetchall()
        self.assertEqual(
            set(rows),
            {("privacy", "privacy-v1"), ("terms", "terms-v1")},
        )

    def test_access_query_does_not_accept_outdated_or_partial_consents(self):
        self.db.execute(
            "INSERT INTO classified_consents(id, user_id, policy_type, policy_version) "
            "VALUES('consent-p-old', 'u1', 'privacy', 'privacy-old')"
        )
        self.db.execute(
            "INSERT INTO classified_consents(id, user_id, policy_type, policy_version) "
            "VALUES('consent-t-current', 'u1', 'terms', 'terms-v1')"
        )
        rows = self.db.execute(
            """SELECT policy_type, policy_version
               FROM classified_consents
               WHERE user_id = ?
                 AND ((policy_type = 'privacy' AND policy_version = ?)
                   OR (policy_type = 'terms' AND policy_version = ?))""",
            ("u1", "privacy-v1", "terms-v1"),
        ).fetchall()
        accepted = {(row[0], row[1]) for row in rows}
        self.assertNotIn(("privacy", "privacy-v1"), accepted)
        self.assertIn(("terms", "terms-v1"), accepted)


    def add_report(self, report_id="report-000000000001"):
        self.db.execute(
            """INSERT INTO classified_reports
               (id, listing_id, reporter_id, reason_code, details)
               VALUES(?, 'listing-000000000001', 'u1', 'prohibited_item',
                      'Contains a prohibited item')""",
            (report_id,),
        )
        self.db.commit()

    def test_reporter_cannot_open_duplicate_active_reports_for_same_listing(self):
        self.add_report()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """INSERT INTO classified_reports
                   (id, listing_id, reporter_id, reason_code)
                   VALUES('report-000000000002', 'listing-000000000001',
                          'u1', 'spam')"""
            )

    def test_reporter_can_report_again_after_prior_report_is_closed(self):
        self.add_report()
        self.db.execute(
            """UPDATE classified_reports
               SET status='resolved', resolved_by='u1',
                   resolution_reason='Reviewed and actioned',
                   last_reviewed_by='u1', last_review_reason='Reviewed and actioned'
               WHERE id='report-000000000001'"""
        )
        self.db.execute(
            """INSERT INTO classified_reports
               (id, listing_id, reporter_id, reason_code)
               VALUES('report-000000000002', 'listing-000000000001',
                      'u1', 'new_evidence')"""
        )
        self.db.commit()
        count = self.db.execute(
            "SELECT COUNT(*) FROM classified_reports WHERE reporter_id='u1'"
        ).fetchone()[0]
        self.assertEqual(count, 2)

    def test_report_evidence_cannot_be_rewritten_or_deleted(self):
        self.add_report()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_reports SET details='Changed evidence' "
                "WHERE id='report-000000000001'"
            )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "DELETE FROM classified_reports WHERE id='report-000000000001'"
            )

    def test_report_cannot_be_closed_without_reviewer_and_resolution_reason(self):
        self.add_report()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_reports SET status='resolved' "
                "WHERE id='report-000000000001'"
            )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """UPDATE classified_reports SET status='dismissed',
                   resolved_by='u1', resolution_reason='   '
                   WHERE id='report-000000000001'"""
            )


    def test_report_rate_limit_allows_five_per_utc_hour(self):
        self.db.execute(
            """INSERT INTO classified_report_rate_limits
               (reporter_id, window_start, request_count)
               VALUES('u1', 1000, 1)"""
        )
        for expected in range(2, 6):
            row = self.db.execute(
                """INSERT INTO classified_report_rate_limits
                   (reporter_id, window_start, request_count)
                   VALUES('u1', 1000, 1)
                   ON CONFLICT(reporter_id, window_start) DO UPDATE
                   SET request_count=request_count + 1
                   WHERE request_count < 5
                   RETURNING request_count"""
            ).fetchone()
            self.assertEqual(row[0], expected)
        blocked = self.db.execute(
            """INSERT INTO classified_report_rate_limits
               (reporter_id, window_start, request_count)
               VALUES('u1', 1000, 1)
               ON CONFLICT(reporter_id, window_start) DO UPDATE
               SET request_count=request_count + 1
               WHERE request_count < 5
               RETURNING request_count"""
        ).fetchone()
        self.assertIsNone(blocked)


    def test_admin_allowlist_and_report_review_audit_are_append_only(self):
        self.db.execute(
            "INSERT INTO classified_admins(user_id, active) VALUES('u1', 1)"
        )
        admin = self.db.execute(
            "SELECT user_id FROM classified_admins WHERE user_id='u1' AND active=1"
        ).fetchone()
        self.assertEqual(admin, ("u1",))
        self.add_report()
        self.db.execute(
            """INSERT INTO classified_report_review_events
               (id, report_id, reviewer_id, from_status, to_status, review_reason)
               VALUES('event-000000000001', 'report-000000000001', 'u1',
                      'open', 'triaged', 'Review started')"""
        )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_report_review_events SET review_reason='rewritten' "
                "WHERE id='event-000000000001'"
            )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "DELETE FROM classified_report_review_events WHERE id='event-000000000001'"
            )

    def test_report_review_event_requires_existing_admin_identity_foreign_key(self):
        self.add_report()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """INSERT INTO classified_report_review_events
                   (id, report_id, reviewer_id, from_status, to_status, review_reason)
                   VALUES('event-000000000002', 'report-000000000001', 'missing-admin',
                          'open', 'triaged', 'Review started')"""
            )


    def test_report_status_change_writes_atomic_review_audit(self):
        self.add_report()
        self.db.execute(
            """UPDATE classified_reports
               SET status='triaged', last_reviewed_by='u1',
                   last_review_reason='Initial review' 
               WHERE id='report-000000000001' AND status='open'"""
        )
        event = self.db.execute(
            """SELECT reviewer_id, from_status, to_status, review_reason
               FROM classified_report_review_events
               WHERE report_id='report-000000000001'"""
        ).fetchone()
        self.assertEqual(event, ("u1", "open", "triaged", "Initial review"))

    def test_report_status_cannot_change_without_review_identity_and_reason(self):
        self.add_report()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """UPDATE classified_reports SET status='triaged'
                   WHERE id='report-000000000001'"""
            )
        status = self.db.execute(
            "SELECT status FROM classified_reports WHERE id='report-000000000001'"
        ).fetchone()[0]
        self.assertEqual(status, "open")

    def test_report_review_audit_rolls_back_with_failed_status_update(self):
        self.add_report()
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                """UPDATE classified_reports
                   SET status='resolved', last_reviewed_by='u1',
                       last_review_reason='  '
                   WHERE id='report-000000000001'"""
            )
        count = self.db.execute(
            "SELECT COUNT(*) FROM classified_report_review_events"
        ).fetchone()[0]
        self.assertEqual(count, 0)


    def test_combined_core_and_extended_edit_increments_version_once(self):
        self.add_image()
        self.approve_current_media_and_listing()
        self.db.execute(
            """UPDATE classified_listings
               SET title='Changed title', brand='Changed brand'
               WHERE id='listing-000000000001'"""
        )
        status, listing_status, version = self.db.execute(
            "SELECT moderation_status, listing_status, content_version "
            "FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()
        self.assertEqual((status, listing_status, version),
                         ("pending_review", "pending", 3))

    def test_seller_name_change_rechecks_every_owned_listing(self):
        self.db.execute(
            """INSERT INTO classified_listings
               (id, owner_id, title, description, category, city_code, policy_version)
               VALUES('listing-000000000002', 'u1', 'Second item',
                      'Second description', 'home', 'aden', 'v1')"""
        )
        self.db.execute(
            "UPDATE classified_profiles SET display_name='New seller name' WHERE user_id='u1'"
        )
        rows = self.db.execute(
            """SELECT id, moderation_status, listing_status, content_version
               FROM classified_listings WHERE owner_id='u1' ORDER BY id"""
        ).fetchall()
        self.assertEqual(rows, [
            ("listing-000000000001", "pending_review", "pending", 2),
            ("listing-000000000002", "pending_review", "pending", 2),
        ])


    def test_publication_requires_at_least_one_image(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listings SET moderation_status='approved', "
                "listing_status='active' WHERE id='listing-000000000001'"
            )

    def test_publication_rejects_image_with_stale_approved_decision_but_quarantined_media(self):
        self.add_image()
        version = self.db.execute(
            "SELECT content_version FROM classified_listings WHERE id='listing-000000000001'"
        ).fetchone()[0]
        self.db.execute(
            """INSERT INTO classified_moderation_decisions
               (id, listing_id, image_id, decision, policy_code, policy_version,
                decision_source, reason_code, content_version)
               VALUES('decision-quarantined-image-0001', 'listing-000000000001',
                      'image-000000000001', 'approved', 'image-check', 'v1',
                      'human', 'image_passed', ?)""",
            (version,),
        )
        with self.assertRaises(sqlite3.IntegrityError):
            self.db.execute(
                "UPDATE classified_listings SET moderation_status='approved', "
                "listing_status='active' WHERE id='listing-000000000001'"
            )


if __name__ == "__main__":
    unittest.main()
