#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

import media_movie_holds
import media_pipeline


class MovieHolds(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.path = self.root / 'movie-holds.json'
        self.native = self.root / 'native.db'
        self.uri = self.native.as_uri() + '?mode=ro'
        self.db = sqlite3.connect(self.native, isolation_level=None)
        self.addCleanup(self.db.close)
        self.db.executescript('''
            CREATE TABLE titles(id,library_id,facet,monitored,deleted_at);
            CREATE TABLE libraries(id,facet);
            CREATE TABLE title_external_ids(title_id,source,external_id);
            CREATE TABLE wanted_items(id,title_id,created_at,status,media_type,episode_id,
                collection_id,series_movie_link_id,grabbed_release);
            CREATE TABLE download_submissions(id,title_id,submitted_at,tracked_state,facet,
                episode_id,collection_id,series_movie_link_id);
            CREATE TABLE download_submission_episode_links(download_id,episode_id);
            CREATE TABLE domain_events(event_id,title_id,occurred_at,facet,event_type);
            CREATE TABLE pending_releases(title_id,wanted_item_id,status,role);
            CREATE TABLE media_files(title_id);
            CREATE TABLE workflow_operations(title_id,status);
            CREATE TABLE imports(status);
            INSERT INTO titles VALUES('t','l','movie',1,NULL);
            INSERT INTO libraries VALUES('l','movie');
            INSERT INTO wanted_items VALUES('w','t','2020-01-01T00:00:00Z','paused','movie',NULL,NULL,NULL,NULL);
            INSERT INTO download_submissions VALUES('s','t','2020-01-02T00:00:00Z','imported','movie',NULL,NULL,NULL);
            INSERT INTO domain_events VALUES('e','t','2020-01-03T00:00:00Z','movie','import_completed');
        ''')
        self.hold = dict(libraryId='l', titleId='t', wantedId='w', episodeId=None,
                         submissionId='s', importEventId='e', createdAt='2020-01-01T00:00:00Z',
                         submittedAt='2020-01-02T00:00:00Z', occurredAt='2020-01-03T00:00:00Z')

    def install(self):
        self.path.write_text(json.dumps([self.hold]))
        self.path.chmod(0o600)

    def check(self, alert=False):
        bad = {}
        media_movie_holds.check(self.root, self.uri, bad)
        self.assertEqual(set(bad), {'movie-holds'} if alert else set())

    def test_no_registration_no_access_or_files(self):
        with patch.object(sqlite3, 'connect') as connect:
            self.check()
            connect.assert_not_called()
        self.assertEqual(list(self.root.iterdir()), [self.native])

    def test_invalid_input(self):
        self.install()
        self.path.chmod(0o644)
        self.check(True)
        self.path.chmod(0o600)
        for value in ([], {}, [self.hold]*2, [dict(self.hold, episodeId='x')],
                      [dict(self.hold, createdAt='?')], [dict(self.hold, extra=True)]):
            self.path.write_text(json.dumps(value))
            self.check(True)
        self.path.write_text('[{"episodeId":null,' + json.dumps(self.hold)[1:] + ']')
        self.check(True)
        self.path.unlink()
        self.path.symlink_to(self.native)
        self.check(True)

    def test_registration_survives_first_failed_read_and_input_replacement(self):
        self.install()
        self.db.execute("UPDATE wanted_items SET status='completed'")
        self.check(True)
        self.path.unlink()
        self.check(True)
        self.db.execute("UPDATE wanted_items SET status='paused'")
        self.install()
        self.check()
        self.db.execute("UPDATE download_submissions SET id='replacement'")
        self.hold['submissionId'] = 'replacement'
        self.install()
        self.check(True)
        self.path.write_text('[]')
        self.check(True)

    def test_exact_history_and_no_overlapping_work(self):
        self.install()
        snapshot = sqlite3.connect(":memory:")
        self.addCleanup(snapshot.close)
        self.db.backup(snapshot)
        original = self.native.read_bytes()
        self.check()
        self.assertEqual(self.native.read_bytes(), original)
        for sql in (
            "UPDATE titles SET monitored=0", "UPDATE titles SET deleted_at=1",
            "UPDATE titles SET library_id='other'", "UPDATE libraries SET facet='series'",
            "UPDATE wanted_items SET created_at='changed'", "UPDATE wanted_items SET status='wanted'",
            "UPDATE wanted_items SET episode_id='x'", "UPDATE wanted_items SET id='other'",
            "UPDATE wanted_items SET grabbed_release='{}'", 'DELETE FROM wanted_items',
            'INSERT INTO wanted_items SELECT * FROM wanted_items',
            "UPDATE download_submissions SET episode_id='x'", 'DELETE FROM download_submissions',
            "UPDATE download_submissions SET tracked_state='failed'",
            "UPDATE download_submissions SET submitted_at='changed'",
            "INSERT INTO download_submission_episode_links VALUES('s','x')",
            'INSERT INTO download_submissions SELECT * FROM download_submissions',
            "UPDATE domain_events SET event_id='other'", 'DELETE FROM domain_events',
            'INSERT INTO domain_events SELECT * FROM domain_events',
            "INSERT INTO pending_releases VALUES('t','other','standby','fallback')",
            "INSERT INTO pending_releases VALUES('other','w','waiting','primary')",
            "INSERT INTO media_files VALUES('t')", "INSERT INTO imports VALUES(NULL)",
            "INSERT INTO workflow_operations VALUES(NULL,'running')",
            "INSERT INTO workflow_operations VALUES('t','queued')", 'DROP TABLE media_files',
        ):
            with self.subTest(sql=sql):
                snapshot.backup(self.db)
                self.db.execute(sql)
                self.check(True)
        snapshot.backup(self.db)
        self.check()

    def test_pipeline_alert_without_missing_or_api(self):
        self.install()
        self.check()
        self.path.unlink()
        notifier = Mock()
        notifier.send.return_value = 1
        with patch.multiple(media_pipeline, ROOT=self.root, SCRYER_DB=self.uri,
                            infrastructure=Mock(), check_staging=Mock()):
            media_pipeline.monitor(notifier, Mock(side_effect=OSError), 1)
        self.assertIn('movie-holds', json.loads((self.root / 'alerts.json').read_text()))
        self.assertNotIn(self.hold['submittedAt'], str(notifier.mock_calls))


if __name__ == '__main__':
    unittest.main()
