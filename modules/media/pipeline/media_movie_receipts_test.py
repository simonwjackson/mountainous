#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
import sqlite3
import time
import unittest
from datetime import datetime, timezone
from unittest.mock import patch
from uuid import uuid4

import media_movie_holds as monitor
from media_movie_holds_test import MovieFixture


class Receipts(MovieFixture):
    def setUp(self):
        super().setUp()
        self.install()
        self.event = str(uuid4())
        self.paused = '2020-01-04T00:00:00Z'
        self.db.execute('ALTER TABLE wanted_items ADD COLUMN updated_at')
        self.db.execute('UPDATE wanted_items SET updated_at=?', (self.paused,))
        self.check()
        self.start = int(time.time()) + 10
        self.clock = self.enterContext(patch.object(monitor.time, 'time', return_value=self.start))
        self.updated = datetime.fromtimestamp(self.start + 1, timezone.utc).isoformat()

    def authorize(self):
        monitor.attest(self.root, self.uri, self.hold, self.event, monitor.AUTHORIZED, self.paused)

    def transition(self):
        self.db.execute("UPDATE wanted_items SET status='wanted',updated_at=?", (self.updated,))
        self.clock.return_value = self.start + 2

    def complete(self):
        monitor.attest(self.root, self.uri, self.hold, self.event, monitor.COMPLETED, self.updated)

    def test_separate_attestations_and_permanent_history(self):
        before = self.native.read_bytes()
        self.authorize()
        self.assertEqual(before, self.native.read_bytes())
        self.check(True)
        with self.assertRaises(ValueError):
            self.complete()
        self.transition()
        self.check(True)
        before = self.native.read_bytes()
        self.complete()
        self.assertEqual(before, self.native.read_bytes())
        self.check()
        self.db.executescript('''
            INSERT INTO download_submissions(id,title_id) VALUES('new','t');
            INSERT INTO media_files VALUES('t');
            UPDATE wanted_items SET status='completed';
        ''')
        self.check()
        with self.assertRaises(ValueError):
            self.complete()
        with self.assertRaises(ValueError):
            self.authorize()
        self.db.execute("UPDATE titles SET library_id='different'")
        self.check(True)
        self.db.execute("UPDATE titles SET library_id='l'")
        self.check()
        self.path.unlink()
        self.check(True)

    def test_no_retroactive_authorization_or_automatic_release(self):
        self.transition()
        self.check(True)
        with self.assertRaises(ValueError):
            self.authorize()
        with self.assertRaises(ValueError):
            self.complete()
        self.check(True)

    def test_event_replay_and_rebinding(self):
        self.authorize()
        with self.assertRaises(ValueError):
            self.authorize()
        self.transition()
        with self.assertRaises(ValueError):
            monitor.attest(self.root, self.uri, self.hold, str(uuid4()), monitor.COMPLETED, self.updated)
        for field in monitor.KEYS:
            with self.assertRaises(ValueError):
                monitor.attest(self.root, self.uri, dict(self.hold, **{field: 'different'}),
                               self.event, monitor.COMPLETED, self.updated)
        self.db.execute("UPDATE domain_events SET event_id='different'")
        with self.assertRaises(ValueError):
            self.complete()
        self.check(True)

    def test_stale_future_or_expired_transition(self):
        self.authorize()
        self.transition()
        for offset in (-1, 0, 3):
            self.updated = datetime.fromtimestamp(self.start + offset, timezone.utc).isoformat()
            self.db.execute('UPDATE wanted_items SET updated_at=?', (self.updated,))
            with self.assertRaises(ValueError):
                self.complete()
        self.clock.return_value += monitor.WINDOW
        with self.assertRaises(ValueError):
            self.complete()
        self.check(True)

    def test_distinct_client_item_and_token_never_replace_canonical_identity(self):
        self.db.execute('ALTER TABLE download_submissions ADD COLUMN download_client_item_id')
        self.db.execute("UPDATE download_submissions SET download_client_item_id='item'")
        self.authorize()
        self.transition()
        self.db.execute("UPDATE imports SET canonical_download_id='token'")
        with self.assertRaises(ValueError):
            self.complete()
        self.db.execute("UPDATE imports SET canonical_download_id='s',download_id='item'")
        with self.assertRaises(ValueError):
            self.complete()
        self.db.execute("UPDATE imports SET download_id='token'")
        self.complete()
        self.check()

    def test_receipt_storage_failures(self):
        self.authorize()
        journal = sqlite3.connect(self.root / 'movie-holds.db', isolation_level=None)
        self.addCleanup(journal.close)
        for sql in ('DELETE FROM request_receipts', "UPDATE request_receipts SET event='other'"):
            with self.assertRaises(sqlite3.IntegrityError):
                journal.execute(sql)
        journal.execute('DROP TABLE request_receipts')
        self.check(True)


if __name__ == '__main__':
    unittest.main()
