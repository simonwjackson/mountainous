import sqlite3
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

import media_pipeline as pipeline


class NativeCoverage(unittest.TestCase):
    now = int(pipeline.epoch('2026-12-19T00:00:00Z'))
    item = dict(id='w', titleId='show', episodeId='e', libraryId='l', status='WANTED',
                seasonNumber=None, lastSearchAt='2026-12-18T23:59:00Z', latestReleaseDecision=None)

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        path = root / 'scryer.db'
        self.snapshot = root / 'native-coverage.json'
        self.db = sqlite3.connect(path)
        self.addCleanup(self.db.close)
        self.db.executescript('''
            CREATE TABLE indexers(id TEXT PRIMARY KEY,is_enabled,enable_auto_search,disabled_until);
            INSERT INTO indexers VALUES ('a',1,1,NULL),('b',1,1,'2026-12-19'),('off',0,1,NULL),
                ('manual',1,0,NULL),('backoff',1,1,'2026-12-20');
            CREATE TABLE titles(id TEXT PRIMARY KEY,library_id,facet,deleted_at);
            INSERT INTO titles VALUES ('show','l','series',NULL),('film','l','movie',NULL);
            CREATE TABLE episodes(id TEXT PRIMARY KEY,title_id);
            INSERT INTO episodes VALUES ('e','show');
            CREATE TABLE wanted_items(id TEXT PRIMARY KEY,title_id,episode_id,status);
            INSERT INTO wanted_items VALUES ('w','show','e','wanted'),('m','film',NULL,'wanted');
            CREATE TABLE scope_indexer_coverage(scope_key,facet,indexer_id,searched_at,
                PRIMARY KEY(scope_key,facet,indexer_id));
            INSERT INTO scope_indexer_coverage VALUES
                ('episode:e','series','a','2026-12-18T00:00:01Z'),
                ('episode:e','series','b','2026-12-18T00:00:00Z'),
                ('episode:e','anime','b','2026-12-19'),('collection:c','series','b','2026-12-19'),
                ('title:film','movie','a','2026-12-19'),('title:film','movie','b','2026-12-19');
        ''')
        patches = patch.multiple(pipeline, ROOT=root, SCRYER_DB=path.as_uri() + '?mode=ro')
        patches.start()
        self.addCleanup(patches.stop)

    def test_recent_search_and_complete_observer_do_not_cover_stale_provider(self):
        api = Mock()
        with self.db:
            self.db.execute("DELETE FROM scope_indexer_coverage WHERE scope_key='title:film'")
        film = dict(self.item, id='m', episodeId=None, titleId='film', lastSearchAt=None)
        page = dict(items=[self.item, film], hasMore=False, totalCount=2)
        api.graphql.side_effect = [dict(wantedItems=page)]
        with patch.multiple(pipeline, infrastructure=Mock(), operations=Mock(), check_staging=Mock(),
                            inventory=Mock(), query=Mock(return_value=[]), proof_complete=Mock(return_value=True),
                            enough_space=Mock(return_value=True), alerts=Mock()):
            with patch.object(pipeline.media_acquisition, 'run') as observer:
                pipeline.monitor(Mock(), lambda: api, self.now)
                bad = observer.call_args.args[2]
        self.assertEqual(set(bad), {'decision', 'native-coverage'})
        self.assertIn('2 wanted scopes', bad['native-coverage'])
        api.graphql.assert_called_once_with(pipeline.MISSING, {'offset': 0})
        providers = pipeline.read(self.snapshot)['scopes']['w']['providers']
        self.assertEqual({k: v['state'] for k, v in providers.items()}, {'a': 'recent', 'b': 'stale'})
        self.assertFalse((pipeline.ROOT / 'evidence.json').exists())

    def test_no_parent_wrong_facet_future_or_invalid_credit(self):
        for stamp, state in [(None, 'missing'), ('2026-12-20', 'invalid'), ('bad', 'invalid')]:
            with self.db:
                self.db.execute("DELETE FROM scope_indexer_coverage WHERE facet='series' AND indexer_id='b'")
                if stamp:
                    self.db.execute("INSERT INTO scope_indexer_coverage VALUES ('episode:e','series','b',?)", (stamp,))
            bad = {}
            pipeline.check_native_coverage([dict(self.item, lastSearchAt=None)], bad, self.now)
            self.assertIn('native-coverage', bad)
            self.assertEqual(pipeline.read(self.snapshot)['scopes']['w']['providers']['b']['state'], state)

    def test_fresh_movie_coverage_does_not_clear_search_or_inventory(self):
        film = dict(self.item, id='m', episodeId=None, titleId='film', lastSearchAt=None)
        with self.db:
            self.db.execute("UPDATE wanted_items SET status='completed' WHERE id='w'")
        rows = [film, dict(self.item, status='COMPLETED')]
        api = Mock()
        api.graphql.return_value = dict(wantedItems=dict(items=rows, totalCount=2, hasMore=False))
        bad = {}
        with patch.object(pipeline, 'query', return_value=[]):
            pipeline.backlog(api, bad, self.now)
        pipeline.check_native_coverage(rows, bad, self.now)
        self.assertEqual(set(bad), {'search', 'decision', 'inventory'})
        scopes = pipeline.read(self.snapshot)['scopes']
        self.assertEqual(scopes['m']['scopeKey'], 'title:film')
        self.assertEqual(scopes['w']['native'], 'completed')
        self.assertFalse(scopes['w']['providers'])

    def test_incomplete_snapshot_preserves_last_read(self):
        pipeline.save(self.snapshot, {'prior': True})
        for change in ["UPDATE titles SET library_id='other'", "DELETE FROM indexers",
                       "UPDATE indexers SET disabled_until='bad'", 'DROP TABLE scope_indexer_coverage']:
            with self.subTest(change=change):
                self.db.execute('BEGIN')
                self.db.execute(change)
                with self.assertRaises((ValueError, sqlite3.Error)):
                    # Read uncommitted fixture changes on this connection.
                    pipeline.native_coverage(self.db, [self.item], self.now)
                self.db.rollback()
        self.db.execute('DROP TABLE scope_indexer_coverage')
        bad = {}
        pipeline.check_native_coverage([self.item], bad, self.now)
        self.assertIn('Cannot verify', bad['native-coverage'])
        self.assertEqual(pipeline.read(self.snapshot), {'prior': True})

    def test_batched_projection_is_not_native(self):
        queries = []
        self.db.set_trace_callback(queries.append)
        rows = [dict(self.item, id=str(n)) for n in range(101)]
        scopes = pipeline.native_coverage(self.db, rows, self.now)
        self.assertEqual(len(scopes), 101)
        self.assertTrue(all(s['native'] == 'projection' for s in scopes.values()))
        self.assertEqual(sum('scope_indexer_coverage' in q for q in queries), 2)


unittest.main()
