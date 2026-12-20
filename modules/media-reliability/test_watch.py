import json
import os
import tempfile
import unittest
from pathlib import Path

from watch import pipeline


class Pipeline(unittest.TestCase):
    def test_recovered_before_poll(self):
        from evidence import Evidence
        import sqlite3
        events = Evidence(sqlite3.connect(':memory:'))
        events.faults(150, set(), {'timer': 'seq'}, onsets={'seq': 100})
        self.assertEqual(events.pending(), {'seq'})
        events.faults(170, set(), {}, onsets={'seq': 100})
        self.assertEqual(events.breaches(1001), {'timer'})
        self.assertEqual(events.db.execute('select onset,resolved from incidents').fetchone(), (100, 150))

    def test_offline_during_entire_incident(self):
        from watch import replay_resolved
        from evidence import Evidence
        import sqlite3
        events = Evidence(sqlite3.connect(':memory:'))
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            with sqlite3.connect(root / 'producer.db') as db:
                db.execute("create table sent as select 'timer' link, 'past' seq, 100 onset, 140 resolved")
            replay_resolved(events, root, 200)
            replay_resolved(events, root, 210)
            self.assertEqual(events.pending(), {'past'})
            self.assertEqual(events.db.execute('select onset,resolved from incidents').fetchall(), [(100,140)])

    def test_refresh_cannot_exhaust_monitor_deadline(self):
        from watch import jobs_with_deadline
        from unittest.mock import patch
        import subprocess
        with patch('watch.subprocess.run', side_effect=subprocess.TimeoutExpired('jobs', 6)) as run:
            with self.assertRaises(subprocess.TimeoutExpired):
                jobs_with_deadline('common')
            self.assertLessEqual(run.call_args.kwargs['timeout'], 6)

    def test_nullable_inventory_and_stale_completion_are_not_clean(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'completed').touch()
            os.utime(root / 'completed', (100, 100))
            (root / 'history.jsonl').write_text(json.dumps(dict(at=100, missing=None, problems={'import': 'bad'})))
            (root / 'alerts.json').write_text('{"import":"agent-123"}')
            self.assertIn("publication-unknown", pipeline(root, 110)[0])
            (root / "publications.json").write_text('{"agent-123":100}')
            self.assertEqual(pipeline(root, 110), ({"inventory-unknown", "import"}, {"import": "agent-123"}, {"agent-123": 100}))
            self.assertIn('worker', pipeline(root, 650)[0])

    def test_direct_submission_cannot_earn_automatic_credit(self):
        from watch import collect_request
        from unittest.mock import patch
        from evidence import Evidence
        import sqlite3
        db = Evidence(sqlite3.connect(':memory:')).db
        direct = dict(started=60, finished=460, size=100, sha256='ab'*32, item='i', job='j', title='t')
        with tempfile.TemporaryDirectory() as directory, patch('watch.Path', return_value=Path(directory)):
            path = Path(directory) / '0.json'
            path.write_text(json.dumps(direct))
            self.assertFalse(collect_request(db, 0, 500))
            path.write_text(json.dumps(dict(direct, monitored=True, searches=1, fetches=1, grabs=1,
                                            provider='local', importStatus='COMPLETED')))
            self.assertTrue(collect_request(db, 0, 500))
