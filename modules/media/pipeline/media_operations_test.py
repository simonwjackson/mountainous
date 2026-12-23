import json
import sqlite3
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

import media_pipeline as pipeline


class Operations(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript('''
            CREATE TABLE workflow_operations(operation_type,created_at,status,error_text,trigger_source,started_at,completed_at);
            CREATE TABLE pending_releases(status,delay_until);
            CREATE TABLE imports(status,created_at);
            CREATE TABLE download_submissions(tracked_state,tracked_state_at);
            CREATE TABLE download_clients(is_enabled,status,updated_at);
        ''')
        self.root = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(patch.multiple(pipeline, LEGACY_STAGING=self.root,
                                         query=lambda db, sql: self.db.execute(sql).fetchall()))
        self.api = Mock()
        self.api.graphql.return_value = dict(acquisitionSettings=dict(enabled=True),
                                             pendingImportCounts=dict(movie=0, series=0, anime=0))

    def run_job(self, key, age, status='failed', trigger='scheduled_interval'):
        self.db.execute('''INSERT INTO workflow_operations VALUES
            (?,datetime('now',?),?,?,?,datetime('now',?),datetime('now',?))''',
            (key, age, status, '401 Unauthorized private' if status == 'failed' else None, trigger, age, age))

    def test_completion_needs_clean_chronological_evidence(self):
        key = 'background_library_refresh_series:family'
        self.run_job(key, '-3 hours')
        self.run_job(key, '-1 hour', 'completed')
        for change in ('completed_at=NULL', 'started_at=NULL', "error_text='failure'",
                       "completed_at=datetime('now','+1 hour')", "started_at=datetime('now','-2 hours')",
                       "completed_at=datetime('now','-2 hours')"):
            with self.subTest(change=change):
                self.db.execute('SAVEPOINT damaged')
                self.db.execute(f"UPDATE workflow_operations SET {change} WHERE status='completed'")
                bad = {}
                pipeline.operations(self.api, bad)
                self.assertIn('refresh', bad)
                self.db.execute('ROLLBACK TO damaged')
                self.db.execute('RELEASE damaged')

    def test_later_scan_is_history_not_auth_proof(self):
        for i in range(7):
            key = 'background_library_refresh_movies:' + str(i)
            self.run_job(key, '-3 hours')
            if i:
                self.run_job(key, '-2 hours')
            self.run_job(key, '-1 hour', 'completed', 'scheduled_startup')
        bad = {}
        history = pipeline.operations(self.api, bad)
        self.assertEqual(bad, {})
        self.assertEqual(len(history), 7)
        self.assertEqual(sum(r['failures'] for r in history), 13)
        self.assertEqual(sum(r['http401'] for r in history), 13)
        self.assertTrue(all(r['laterScheduledRunUtc'] and r['metadataAuth'] == 'not verified by scan'
                            for r in history))
        self.assertNotIn('private', json.dumps(history))

    def test_only_strictly_later_scheduled_completion_clears_old_failure(self):
        key = 'background_library_refresh_series:family'
        self.run_job(key, '-3 days')
        self.run_job(key, '-4 days', 'completed')
        self.run_job(key + '2', '-2 days', 'completed')
        self.run_job(key, '-2 days', 'completed', 'manual')
        self.run_job(key, '-1 day', 'running')
        self.run_job(key, '+1 day', 'completed')
        self.db.execute("INSERT INTO workflow_operations SELECT operation_type,created_at,'completed',"
                        "NULL,trigger_source,created_at,created_at FROM workflow_operations WHERE status='failed'")
        bad = {}
        history = pipeline.operations(self.api, bad)
        self.assertIn('family', bad['refresh'])
        self.assertIsNone(history[0]['laterScheduledRunUtc'])
        self.run_job(key, '-2 hours', 'completed')
        # A future record remains invalid even after a genuine recovery.
        remaining = pipeline.operations(self.api, {})
        self.assertEqual(len(remaining), 1)
        self.assertIsNone(remaining[0]['laterScheduledRunUtc'])
        self.db.execute("DELETE FROM workflow_operations WHERE created_at>datetime('now')")
        self.assertEqual(pipeline.operations(self.api, {}), [])
        self.run_job(key, '-1 hour')
        bad = {}
        pipeline.operations(self.api, bad)
        self.assertIn('refresh', bad)

    def test_recovery_keeps_history_and_producer_receipt(self):
        key = 'background_library_refresh_anime:a'
        self.run_job(key, '-2 hours')
        notifier = Mock()
        notifier.send.return_value = 'seq'
        with patch.multiple(pipeline, ROOT=self.root, infrastructure=Mock(), check_staging=Mock(),
                            backlog=Mock(return_value=[]), inventory=Mock(), enough_space=Mock(return_value=True),
                            check_native_coverage=Mock()):
            pipeline.monitor(notifier, lambda: self.api, 100)
            self.run_job(key, '-1 hour', 'completed')
            pipeline.monitor(notifier, lambda: self.api, 200)
        notifier.clear.assert_called_once_with('seq')
        first, last = map(json.loads, (self.root / 'history.jsonl').read_text().splitlines())
        self.assertIn('refresh', first['problems'])
        self.assertEqual(last['problems'], {})
        self.assertEqual(last['refreshFailures'][0]['operation'], key)
        self.assertEqual(pipeline.read(self.root / 'publications.json'), {'seq': 100})
        journal = sqlite3.connect(self.root / 'producer.db')
        self.addCleanup(journal.close)
        self.assertEqual(journal.execute('SELECT seq,link,onset,resolved IS NOT NULL FROM sent').fetchall(),
                         [('seq', 'refresh', 100, 1)])

    def test_only_delays_strictly_over_an_hour_old(self):
        self.db.create_function('unixepoch', 0, lambda: 1735689600)  # 2025-01-01 00:00 UTC
        for status in ('waiting', 'processing'):
            self.db.executemany('INSERT INTO pending_releases VALUES (?,?)', [
                (status, '2024-12-31T23:00:00Z'), (status, '2025-01-01T00:30:00+01:00'),
                (status, '2025-01-01T01:00:00Z')])
        for status in ('standby', 'grabbed', 'superseded', 'expired', 'dismissed'):
            self.db.executemany('INSERT INTO pending_releases VALUES (?,?)',
                                [(status, delay) for delay in (None, 'private', '2000-01-01T00:00:00Z')])
        bad = {}
        pipeline.operations(self.api, bad)
        self.assertEqual(bad, {})
        self.db.executemany('INSERT INTO pending_releases VALUES (?,?)', [
            ('waiting', '2024-12-31T22:59:59.999Z'), ('processing', '2025-01-01T00:45:00+02:00')])
        pipeline.operations(self.api, bad)
        self.assertIn('1 waiting', bad['pending'])
        self.assertIn('1 processing', bad['pending'])
        self.assertIn('delay_until', bad['pending'])
        self.assertIn('2024-12-31T22:45:00+00:00', bad['pending'])

    def test_missing_delay_is_not_evidence_of_age(self):
        self.db.executemany('INSERT INTO pending_releases VALUES (?,?)', [
            ('waiting', None), ('processing', 'private'), ('waiting', 'now'),
            ('processing', '2025-02-30T00:00:00Z'), ('waiting', ''), ('waiting', '12:00')])
        bad = {}
        pipeline.operations(self.api, bad)
        self.assertIn('6 missing or invalid delay_until', bad['pending'])
        for claim in ('private', 'oldest', 'overdue'):
            self.assertNotIn(claim, bad['pending'])

    def test_review_requires_a_decision_even_if_wanted_completed(self):
        self.db.executescript('''
            CREATE TABLE wanted_items(id,status);
            INSERT INTO wanted_items VALUES ('w','completed');
            ALTER TABLE pending_releases ADD COLUMN wanted_item_id;
            ALTER TABLE pending_releases ADD COLUMN role;
            INSERT INTO pending_releases VALUES ('needs_review','2000-01-01T00:00:00Z','w','primary'),
                ('needs_review',NULL,'w','primary'), ('needs_review','2999-01-01T00:00:00Z','w','primary');
        ''')
        bad = {}
        pipeline.operations(self.api, bad)
        self.assertIn('3 need human review', bad['pending'])
        self.assertIn('1 missing or invalid delay_until', bad['pending'])
        self.assertIn('blocklists', bad['pending'])
        for claim in ('oldest', 'overdue', 'expired'):
            self.assertNotIn(claim, bad['pending'])

    def test_unknown_pending_status_is_not_silently_terminal(self):
        self.db.execute("INSERT INTO pending_releases VALUES (NULL,NULL),('private',NULL)")
        bad = {}
        pipeline.operations(self.api, bad)
        self.assertIn('2 unknown statuses', bad['pending'])
        self.assertNotIn('private', bad['pending'])

    def test_other_failures_and_pending_guidance(self):
        self.run_job('acquisition_search', '-1 hour')
        self.run_job('background_library_refresh_anime:a', '-1 hour', trigger='manual')
        self.db.execute("INSERT INTO pending_releases VALUES ('waiting',datetime('now','-2 hours'))")
        bad = {}
        self.assertEqual(pipeline.operations(self.api, bad), [])
        self.assertEqual(set(bad), {'workflow', 'pending'})
        self.assertIn('2 other workflow failures', bad['workflow'])
        self.assertIn('blocklists', bad['pending'])
        self.assertNotIn('dismiss obsolete', bad['pending'].lower())


unittest.main()
