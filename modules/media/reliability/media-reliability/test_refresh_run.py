import sqlite3
import unittest

from refresh_run import STATUS_SQL


class RefreshRun(unittest.TestCase):
    def test_only_clean_completions_count(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.execute('CREATE TABLE runs(status,created_at,started_at,completed_at,error_text)')
        db.executemany('INSERT INTO runs VALUES (?,?,?,?,?)', [
            ('completed', '2020-01-01', '2020-01-01', '2020-01-01', None),
            ('completed', '2020-01-01', 'invalid', '2020-01-02', None),
            ('completed', '2020-01-01', '2020-01-02', '2020-01-01', None),
            ('completed', '2020-01-01', '2020-01-01', '2020-01-01', '401'),
            ('running', '2020-01-01', '2020-01-01', None, None),
        ])
        states = [r[0] for r in db.execute(f'SELECT {STATUS_SQL} FROM runs ORDER BY rowid')]
        self.assertEqual(states, ['completed', 'failed', 'failed', 'failed', 'running'])
