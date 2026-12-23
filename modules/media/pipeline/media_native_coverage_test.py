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
            CREATE TABLE libraries(id TEXT PRIMARY KEY,facet,name);
            INSERT INTO libraries VALUES ('l','series','TV'),('idle','series','Idle'),
                ('shared','series','Shared'),('movies','movie','Movies');
            CREATE TABLE settings_definitions(id,scope,key_name,default_value_json);
            INSERT INTO settings_definitions VALUES ('r','system','indexer.routing','{}');
            CREATE TABLE settings_values(setting_definition_id,scope,scope_id,value_json);
            CREATE TABLE indexers(id TEXT PRIMARY KEY,is_enabled,enable_auto_search,disabled_until);
            INSERT INTO indexers VALUES ('a',1,1,NULL),('b',1,1,'2026-12-19'),('off',0,1,NULL),
                ('manual',1,0,NULL),('backoff',1,1,'2026-12-20');
            CREATE TABLE titles(id TEXT PRIMARY KEY,library_id,facet,deleted_at,monitored DEFAULT 1);
            INSERT INTO titles(id,library_id,facet) VALUES ('show','l','series'),('film','movies','movie'),
                ('other','shared','series');
            CREATE TABLE collections(id TEXT PRIMARY KEY,title_id);
            INSERT INTO collections VALUES ('c','show');
            CREATE TABLE episodes(id TEXT PRIMARY KEY,title_id,collection_id DEFAULT 'c',season_number DEFAULT '1',
                monitored DEFAULT 1,air_date DEFAULT '2026-12-18');
            INSERT INTO episodes(id,title_id) VALUES ('e','show');
            CREATE TABLE wanted_items(id TEXT PRIMARY KEY,title_id,episode_id,status,media_type,
                collection_id,series_movie_link_id);
            INSERT INTO wanted_items(id,title_id,episode_id,status,media_type) VALUES
                ('w','show','e','wanted','episode'),('m','film',NULL,'wanted','movie');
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

    def test_facet_blocks_two_libraries_even_without_wanted_items(self):
        self.db.executescript('''
            INSERT INTO settings_values VALUES
                ('r','system','series','{"manual":{},"a":{"enabled":false}}'),
                ('r','system','idle','{}'),
                ('r','system','shared',json_quote('{"a":{},"b":{},"backoff":{},"off":{}}')),
                ('r','system',NULL,'{"manual":{}}');
        ''')
        for rows in ([], [self.item]):
            bad = {}
            pipeline.check_native_coverage(rows, bad, self.now)
            self.assertEqual({k for k in bad if k.startswith('routing:')}, {'routing:l', 'routing:idle'})
            self.assertIn('facet', bad['routing:l'])
            snapshot = pipeline.read(self.snapshot)
            routing = snapshot['routing']
            self.assertEqual(routing['idle']['automatic'], [])
            self.assertEqual(routing['l']['enabled'], ['manual'])
            self.assertEqual(routing['shared']['automatic'], ['a', 'b', 'backoff'])
            self.assertEqual(routing['shared']['source'], 'library')
            self.assertEqual(routing['movies']['source'], 'default')
        self.assertIn('1 wanted scopes', bad['native-coverage'])
        self.assertEqual(snapshot['scopes']['w']['providers']['b']['state'], 'stale')
        self.assertEqual(snapshot['scopes']['w']['libraryId'], 'l')

    def test_nonempty_disabled_override_never_falls_back_or_counts_as_covered(self):
        self.db.executescript('''
            INSERT INTO settings_values VALUES ('r','system','series','{"a":{}}'),
                ('r','system','l','{"a":{"enabled":false},"off":{},"unknown":{}}');
            UPDATE scope_indexer_coverage SET searched_at='2026-12-19';
        ''')
        bad = {}
        pipeline.check_native_coverage([self.item], bad, self.now)
        self.assertEqual(set(bad), {'routing:l', 'native-coverage'})
        self.assertIn('library', bad['routing:l'])

    def test_no_automatic_indexers_keeps_wanted_scope_and_alerts_every_library(self):
        with self.db:
            self.db.execute('UPDATE indexers SET enable_auto_search=0')
        bad = {}
        pipeline.check_native_coverage([self.item], bad, self.now)
        self.assertEqual(set(bad), {'routing:l', 'routing:movies', 'routing:idle', 'routing:shared',
                                    'native-coverage'})
        self.assertIn('1 wanted scopes', bad['native-coverage'])
        self.assertEqual(pipeline.read(self.snapshot)['scopes']['w']['providers'], {})

    def test_routing_failure_keeps_last_snapshot_even_with_no_wanted_items(self):
        pipeline.save(self.snapshot, {'prior': True})
        self.db.execute('DROP TABLE settings_values')
        bad = {}
        pipeline.check_native_coverage([], bad, self.now)
        self.assertIn('Cannot verify', bad['native-coverage'])
        self.assertEqual(pipeline.read(self.snapshot), {'prior': True})
        alerts = pipeline.ROOT / 'alerts.json'
        pipeline.save(alerts, {'routing:l': 7})
        notifier = Mock()
        notifier.send.side_effect = [8, 9]
        pipeline.alerts(notifier, bad, alerts)
        notifier.clear.assert_not_called()

    def test_recent_search_and_complete_observer_do_not_cover_stale_provider(self):
        api = Mock()
        with self.db:
            self.db.execute("DELETE FROM scope_indexer_coverage WHERE scope_key='title:film'")
        film = dict(self.item, id='m', episodeId=None, titleId='film', libraryId='movies', lastSearchAt=None)
        page = dict(items=[self.item, film], hasMore=False, totalCount=2)
        api.graphql.side_effect = [dict(wantedItems=page)]
        evidence = {}
        for row in page['items']:
            session = 'session-' + row['id']
            receipts = {}
            for i, name in enumerate(pipeline.INDEXERS, 1):
                run = dict(id=session + name, session=session, count=0, persisted=0, sources=[])
                receipts[name] = dict(complete=True, results=0, contact=self.now, indexerId=str(i),
                                      historyId=len(evidence) * 3 + i, runs=[run])
            evidence[row['id']] = dict(session=session, indexers=receipts, candidates=[], eligible=False,
                                       decisions=['no_results'], searched=self.now)
        pipeline.save(pipeline.ROOT / 'evidence.json', evidence)
        with patch.multiple(pipeline, infrastructure=Mock(), operations=lambda api, bad: [], check_staging=Mock(),
                            inventory=Mock(), query=Mock(return_value=[]),
                            enough_space=Mock(return_value=True), alerts=Mock()):
            with patch.object(pipeline.media_acquisition, 'run') as observer:
                pipeline.monitor(Mock(), lambda: api, self.now)
                bad = observer.call_args.args[2]
        self.assertEqual(set(bad), {'decision', 'native-coverage'})
        self.assertIn('2 wanted scopes', bad['native-coverage'])
        api.graphql.assert_called_once_with(pipeline.MISSING, {'offset': 0})
        providers = pipeline.read(self.snapshot)['scopes']['w']['providers']
        self.assertEqual({k: v['state'] for k, v in providers.items()}, {'a': 'recent', 'b': 'stale'})
        self.assertEqual(pipeline.read(pipeline.ROOT / 'evidence.json'), evidence)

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
        film = dict(self.item, id='m', episodeId=None, titleId='film', libraryId='movies', lastSearchAt=None)
        with self.db:
            self.db.execute("UPDATE wanted_items SET status='completed' WHERE id='w'")
            self.db.execute("UPDATE scope_indexer_coverage SET searched_at='2026-12-19'")
        rows = [film, dict(self.item, status='COMPLETED')]
        api = Mock()
        api.graphql.return_value = dict(wantedItems=dict(items=rows, totalCount=2, hasMore=False))
        bad = {}
        with patch.object(pipeline, 'query', return_value=[]):
            pipeline.backlog(api, bad, self.now)
        pipeline.check_native_coverage(rows, bad, self.now)
        self.assertEqual(set(bad), {'search', 'decision', 'inventory'})
        self.assertIn('2 affected', bad['search'])
        scopes = pipeline.read(self.snapshot)['scopes']
        self.assertEqual(scopes['m']['scopeKey'], 'title:film')
        self.assertEqual(scopes['w']['native'], 'completed')
        self.assertEqual(scopes['w']['providers']['b']['state'], 'recent')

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

    def test_partial_projection_and_completed_movie_are_separate_gaps(self):
        self.db.executescript("""
            DELETE FROM wanted_items WHERE id='w';
            UPDATE wanted_items SET status='completed';
            DELETE FROM scope_indexer_coverage WHERE scope_key='title:film' AND indexer_id='a';
        """)
        rows = [dict(self.item, id='episode:e', seasonNumber='1'),
                dict(self.item, id='m', episodeId=None, titleId='film', libraryId='movies', status='COMPLETED')]
        bad = {}
        pipeline.check_native_coverage(rows, bad, self.now)
        self.assertIn('0 wanted scopes, 1 projections and 1 completed', bad['native-coverage'])
        scopes = pipeline.read(self.snapshot)['scopes']
        projected = scopes['episode:e']
        self.assertEqual(projected['native'], 'projection')
        self.assertEqual(projected['scopeKey'], 'episode:e')
        self.assertEqual(projected['providers']['a']['state'], 'recent')
        self.assertEqual(projected['providers']['b']['state'], 'stale')
        self.assertEqual(scopes['m']['providers']['a']['state'], 'missing')
        self.assertEqual(scopes['m']['providers']['b']['state'], 'recent')

    def test_projection_contradictions_preserve_last_snapshot(self):
        pipeline.save(self.snapshot, {'prior': True})
        self.db.executescript("DELETE FROM wanted_items WHERE id='w';")
        projected = dict(self.item, id='episode:e')
        for fields, change in [
            (dict(id='arbitrary'), ''), (dict(status='COMPLETED'), ''), (dict(libraryId='shared'), ''),
            (dict(titleId='other', libraryId='shared'), ''), (dict(seasonNumber='2'), ''),
            ({}, "UPDATE titles SET deleted_at='yesterday'"), ({}, 'UPDATE titles SET monitored=0'),
            ({}, "UPDATE titles SET facet='anime'"), ({}, 'UPDATE episodes SET monitored=0'),
            ({}, "UPDATE episodes SET air_date='2026-12-22'"), ({}, 'UPDATE episodes SET air_date=NULL'),
            ({}, "UPDATE collections SET title_id='other'"),
            ({}, "UPDATE wanted_items SET title_id='show',episode_id='e',status='paused'"),
            ({}, "UPDATE wanted_items SET title_id='other',episode_id='e'"),
            ({}, "UPDATE wanted_items SET id='episode:e'"),
        ]:
            with self.subTest(fields=fields, change=change):
                self.db.execute('BEGIN')
                self.db.execute(change)
                with self.assertRaises(ValueError):
                    pipeline.native_coverage(self.db, [dict(projected, **fields)], self.now)
                self.db.rollback()
        self.db.executescript("UPDATE wanted_items SET title_id='other',episode_id='e';")
        bad = {}
        pipeline.check_native_coverage([projected], bad, self.now)
        self.assertIn('Cannot verify', bad['native-coverage'])
        self.assertEqual(pipeline.read(self.snapshot), {'prior': True})

    def test_completed_movie_rejects_competing_state(self):
        self.db.executescript("""
            UPDATE wanted_items SET status='completed' WHERE id='m';
            INSERT INTO wanted_items(id,title_id,status,media_type) VALUES ('conflict','film','wanted','movie');
        """)
        film = dict(self.item, id='m', episodeId=None, titleId='film', libraryId='movies', status='COMPLETED')
        with self.assertRaises(ValueError):
            pipeline.native_coverage(self.db, [film], self.now)

    def test_batched_fresh_projections_do_not_signal_coverage_gaps(self):
        rows = [dict(self.item, id=f'episode:e{n}', episodeId=f'e{n}') for n in range(101)]
        with self.db:
            self.db.executemany("INSERT INTO episodes(id,title_id) VALUES (?,'show')",
                                [(r['episodeId'],) for r in rows])
            self.db.executemany("INSERT INTO scope_indexer_coverage VALUES (?,'series',?,'2026-12-19')",
                                [(r['id'], p) for r in rows for p in ('a', 'b')])
        queries = []
        self.db.set_trace_callback(queries.append)
        scopes, _ = pipeline.native_coverage(self.db, rows, self.now)
        self.assertEqual(len(scopes), 101)
        self.assertTrue(all(s['native'] == 'projection' and len(s['providers']) == 2 for s in scopes.values()))
        self.assertEqual(sum('scope_indexer_coverage' in q for q in queries), 2)
        bad = dict(identity='conflict', inventory='missing', decision='none')
        pipeline.check_native_coverage(rows, bad, self.now)
        self.assertEqual(bad, dict(identity='conflict', inventory='missing', decision='none'))


unittest.main()
