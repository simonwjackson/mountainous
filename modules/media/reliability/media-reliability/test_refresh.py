import sqlite3
import tempfile
import unittest
from pathlib import Path

from refresh import observe


class Schedule(unittest.TestCase):
    def test_restart_cannot_hide_a_missed_or_failed_library(self):
        source = sqlite3.connect(':memory:')
        self.addCleanup(source.close)
        source.executescript('''
            create table libraries(id, facet);
            insert into libraries values ('anime_default_library','anime'),('a','movie'),('b','movie'),('s','series');
            create table workflow_operations(operation_type,created_at,status,error_text,trigger_source,started_at,completed_at);
        ''')
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'ledger'

            def tick(now, due):
                jobs = [dict(key='background_library_refresh_' + facet,
                             schedule=dict(nextRunAt=f'1970-01-01T0{due}:00:00Z'))
                        for facet in ['anime', 'series', 'movies']]
                ledger = sqlite3.connect(path)
                with ledger:
                    faults = observe(ledger, source, jobs, now)
                ledger.close()
                return faults

            self.assertFalse(tick(3000, 1))
            self.assertFalse(tick(3200, 4))
            source.executescript('''
                insert into workflow_operations(operation_type,created_at,status,error_text,trigger_source) values
                ('background_library_refresh_anime:anime_default_library','1970-01-01T00:40:00Z','failed','not a directory','scheduled_interval'),
                ('background_library_refresh_movies:a','1970-01-01T00:41:00Z','failed','enrollment','scheduled_interval'),
                ('background_library_refresh_movies:b','1970-01-01T01:00:01Z','failed','metadata gateway instance auth rejected (401 Unauthorized)','scheduled_interval'),
                ('background_library_refresh_series:s','1970-01-01T01:00:00Z','failed','gateway request failed (530 <unknown>)','scheduled_interval');
            ''')
            prior = {('anime_default_library', 'path'), ('a', 'enrollment'), ('b', 'auth-401'), ('s', 'gateway-530')}
            self.assertEqual(tick(3899, 4), prior)
            overdue = prior | {('anime_default_library', 'overdue'), ('a', 'overdue')}
            self.assertEqual(tick(3900, 4), overdue)
            self.assertEqual(tick(3910, 4), overdue)
            source.execute("insert into workflow_operations values ('background_library_refresh_anime:anime_default_library','1970-01-01T01:06:00Z','completed',null,'scheduled_startup',null,null)")
            self.assertIn(('anime_default_library', 'failed'), tick(4099, 4))
            source.execute("update workflow_operations set started_at=created_at, completed_at=created_at where status='completed'")
            self.assertEqual(tick(4100, 4), {('a', 'overdue'), ('a', 'enrollment'), ('b', 'auth-401'), ('s', 'gateway-530')})
