import sqlite3
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import media_acquisition
import media_pipeline as pipeline


class IndexerHealth(unittest.TestCase):
    now = pipeline.epoch("2026-12-19T00:00:00Z")

    def test_indexer_failure_without_history_requires_new_success(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.executescript('''
            CREATE TABLE Indexers(Id INTEGER PRIMARY KEY,Name);
            CREATE TABLE IndexerStatus(ProviderId,MostRecentFailure,DisabledTill);
            CREATE TABLE History(Id INTEGER PRIMARY KEY,IndexerId,Date,Successful,EventType DEFAULT 2,Data DEFAULT '{"cached":0}');
            INSERT INTO Indexers VALUES (1,'NZBGeek'),(2,'altHUB'),(3,'NinjaCentral');
            INSERT INTO History(IndexerId,Date,Successful) SELECT Id,'2026-12-18T23:57:00Z',1 FROM Indexers;
            INSERT INTO IndexerStatus VALUES (1,'2026-12-18T23:58:00Z','2026-12-18T23:59:00Z'),
                (2,'2026-12-18T23:58:00Z',NULL),(3,'2026-12-18T23:56:00Z',NULL);
        ''')

        def faults():
            bad = {}
            with patch.object(pipeline, 'command', return_value='active'), patch.object(pipeline, 'isolation', return_value=True), \
                    patch.object(pipeline, 'query', lambda _, sql, args: db.execute(sql, args).fetchall()), \
                    patch.object(pipeline.shutil, 'disk_usage', return_value=SimpleNamespace(free=2**31)), \
                    patch.object(pipeline.os, 'access', return_value=True):
                pipeline.infrastructure(bad, self.now)
            return set(bad)

        self.assertEqual(faults(), {'NZBGeek', 'altHUB'})
        db.execute("INSERT INTO History(Id,IndexerId,Date,Successful) VALUES(4,1,'2026-12-18T23:59:30Z',1)")
        self.assertEqual(faults(), {'altHUB'})


class ProviderContact(unittest.TestCase):
    def test_only_successful_uncached_searches_count(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.executescript('''
            CREATE TABLE History(EventType,Successful,Data);
            INSERT INTO History VALUES (2,1,'{"cached":0}'),(2,1,'{"cached":"0"}'),
                (2,1,'{"cached":"1"}'),(2,1,'{}'),(2,1,'invalid'),
                (1,1,'{"cached":0}'),(2,0,'{"cached":0}');
        ''')
        rows = db.execute(f'SELECT rowid FROM History h WHERE {media_acquisition.UNCACHED_SEARCH}')
        self.assertEqual(rows.fetchall(), [(1,), (2,)])


unittest.main()
