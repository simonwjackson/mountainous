import json
import sqlite3
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError

import media_pipeline as pipeline
from media_pipeline import classify, due, epoch, HOUR


class Pipeline(unittest.TestCase):
    now = epoch('2026-12-19T00:00:00Z')
    item = dict(id='e', titleId='show', episodeId='episode', libraryId='family',
                seasonNumber='2', status='WANTED', lastSearchAt=None,
                latestReleaseDecision=dict(decisionCode='eligible', releaseTitle='NZB',
                                           createdAt='2026-12-10T00:00:00Z'))

    def test_incomplete_reads_keep_observations_alerts_and_hold_automation(self):
        page = dict(items=[self.item], hasMore=True, totalCount=2)
        empty = dict(items=[], hasMore=False, totalCount=0)
        counts = dict(acquisitionSettings=dict(enabled=True),
                      pendingImportCounts=dict(movie=0, series=0, anime=0))
        denied = HTTPError('private', 401, 'private', {}, None)
        for name, replies in [
            ('known empty', [counts, dict(wantedItems=empty)]),
            ('credentials', [denied]),
            ('second page', [counts, dict(wantedItems=page), denied]),
            ('moving total', [counts, dict(wantedItems=page), dict(wantedItems=dict(empty, totalCount=1))]),
            ('partial counts', [dict(counts, pendingImportCounts={}), dict(wantedItems=empty)]),
            ('missing decision fields', [counts, dict(wantedItems=dict(page, items=[dict(self.item,
                latestReleaseDecision={})], hasMore=False, totalCount=1))]),
            ('inventory unavailable', [counts, dict(wantedItems=dict(page, hasMore=False, totalCount=1))]),
            ('invalid timestamp', [counts, dict(wantedItems=dict(page, items=[dict(self.item, lastSearchAt='bad')],
                                                                  hasMore=False, totalCount=1))]),
            ('partial row', [counts, dict(wantedItems=dict(page, items=[dict(self.item, id=None)],
                                                           hasMore=False, totalCount=1))]),
        ]:
            with self.subTest(name=name), TemporaryDirectory() as tmp:
                root = Path(tmp)
                for file in ('missing.json', 'ledger.json', 'evidence.json', 'observations.db'):
                    (root / file).write_text('' if file == 'observations.db' else '{}')
                pipeline.save(root / 'alerts.json', {'review': 17})
                actions = []

                def query(db, sql):
                    if db.startswith('jellyfin') and name == 'inventory unavailable':
                        raise OSError('private')
                    return [(0, None)] if 'count(*)' in sql else []

                def graphql(*args):
                    reply = replies.pop(0)
                    if isinstance(reply, Exception):
                        raise reply
                    return reply

                api = SimpleNamespace(graphql=graphql, mutate=lambda *args: actions.append(args))
                notifier = SimpleNamespace(send=lambda *args: 42, clear=lambda seq: actions.append(seq) or True)
                coverage = Mock()
                with patch.multiple(pipeline, ROOT=root, LEGACY_STAGING=root,
                                    check_native_coverage=coverage,
                                    infrastructure=lambda *args: None, check_staging=lambda _: None,
                                    enough_space=lambda: True, isolation=lambda: True,
                                    active_search=lambda: False,
                                    query=query):
                    pipeline.monitor(notifier, lambda: api, self.now)
                sample = json.loads((root / 'history.jsonl').read_text())
                if name == 'known empty':
                    coverage.assert_called_once_with([], {}, self.now)
                    self.assertEqual(sample['missing'], 0)
                    self.assertEqual(sample['problems'], {})
                    self.assertEqual(actions, [17])
                    self.assertEqual(pipeline.read(root / 'missing.json'), [])
                    continue
                self.assertIsNone(sample['missing'])
                problem = 'jellyfin-scan' if name == 'inventory unavailable' else 'scryer-api'
                self.assertIn(problem, sample['problems'])
                if name in ('credentials', 'second page'):
                    self.assertIn('401', sample['problems']['scryer-api'])
                self.assertNotIn('private', str(sample))
                self.assertEqual(actions, [])
                self.assertEqual(pipeline.read(root / 'alerts.json')['review'], 17)
                self.assertEqual(pipeline.read(root / 'alerts.json')[problem], 42)
                for file in ('missing.json', 'ledger.json', 'evidence.json', 'observations.db'):
                    self.assertEqual((root / file).read_bytes(), b'' if file == 'observations.db' else b'{}')

    def test_failed_submission_is_not_a_missed_grab(self):
        result = classify([self.item], {('show','nzb'): 'failed'}, self.now)
        self.assertEqual(result['failed'], [self.item])
        self.assertEqual(result['grab'], [])
        self.assertEqual(classify([self.item], {}, self.now)['grab'], [self.item])

    def test_worker_requires_recent_completion_and_active_timer(self):
        from media_pipeline import worker_faults
        for stamp in (None, self.now + 1, self.now - 540):
            self.assertIn('worker', worker_faults(True, stamp, self.now))
        self.assertIn('timer', worker_faults(False, self.now, self.now))
        self.assertEqual(worker_faults(True, self.now - 430, self.now), {})

    def test_ledger_keeps_new_requests_and_repeated_transitions(self):
        from media_pipeline import record_inventory
        from tempfile import TemporaryDirectory
        from pathlib import Path
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            second = dict(self.item, id='next', episodeId='next-episode')
            for rows in ([self.item], [second], [second], [], [second]):
                ledger = record_inventory(root, [self.item], rows, {}, {}, self.now)
            self.assertEqual({r['id'] for r in ledger}, {'e', 'next'})
            with sqlite3.connect(root / 'observations.db') as db:
                changes = db.execute('SELECT value FROM changes WHERE item=? ORDER BY seq', ('next',)).fetchall()
            self.assertEqual(len(changes), 3)
            self.assertEqual(ledger[0]['state'], 'unresolved')

    def test_timer_budget_survives_restart_and_expires(self):
        with TemporaryDirectory() as folder, patch.object(pipeline, 'ROOT', Path(folder)):
            self.assertTrue(pipeline.reserve_restart('monitor', 10000))
            self.assertFalse(pipeline.reserve_restart('monitor', 10010))
            self.assertTrue(pipeline.reserve_restart('monitor', 10130))
            self.assertTrue(pipeline.reserve_restart('monitor', 10260))
            self.assertFalse(pipeline.reserve_restart('monitor', 10400))
            self.assertTrue(pipeline.reserve_restart('monitor', 13601))

    def test_only_exact_primary_coverage_counts(self):
        db = sqlite3.connect(':memory:')
        db.executescript('''
          create table titles(id,library_id,facet,deleted_at);
          create table episodes(id,title_id);
          create table media_files(id,title_id,role,file_path,created_at,scan_status);
          create table file_episode_map(file_id,episode_id,role);
          insert into titles values('t','l','series',NULL);
          insert into episodes values('e','t'),('foreign','other');
          insert into media_files values(1,'t','primary','file',NULL,'scanned');
          insert into file_episode_map values(1,'e','primary');
        ''')
        with patch.object(pipeline, 'query', lambda _,sql: list(db.execute(sql))):
            self.assertEqual(len(pipeline.primary_files()), 1)
            for change in ["update media_files set role='extra'", "update file_episode_map set role='extra'",
                           "update file_episode_map set episode_id='foreign'"]:
                db.execute(change)
                self.assertEqual(pipeline.primary_files(), [])
                db.rollback()

    def test_restore_metadata_cannot_verify_search(self):
        rows = [dict(self.item, lastSearchAt='2026-12-18T23:59:59Z'),
                dict(self.item, id='movie', episodeId=None, seasonNumber=None, status='COMPLETED',
                     titleId='film', lastSearchAt='2026-12-20T00:00:00Z')]
        self.assertEqual(classify(rows, {}, self.now)['search'], rows)
        bad = self.backlog(rows, {})
        self.assertIn('2', bad['search'])
        self.assertIn('unverified', bad['search'])
        self.assertIn('inventory', bad)
        for message in bad.values():
            self.assertNotRegex(message, 'never|oldest|overdue|2026-12')

    def backlog(self, rows, evidence):
        api = Mock()
        api.graphql.return_value = dict(wantedItems=dict(items=rows, hasMore=False, totalCount=len(rows)))
        bad = {}
        with TemporaryDirectory() as tmp, patch.multiple(pipeline, ROOT=Path(tmp), query=Mock(return_value=[])):
            pipeline.save(Path(tmp) / 'evidence.json', evidence)
            self.assertEqual(pipeline.backlog(api, bad, self.now), rows)
        api.graphql.assert_called_once_with(pipeline.MISSING, {'offset': 0})
        return bad

    def test_rotation_is_library_scoped(self):
        rows = [self.item,dict(self.item, libraryId='simon',titleId='other')]
        key, target = due(rows, {}, self.now)
        self.assertEqual(target,dict(wantedKind='MISSING',libraryIds=['family'],titleId='show',seasonNumber=2))
        self.assertEqual(due(rows, {key:self.now}, self.now+HOUR)[1]['libraryIds'], ['simon'])
        self.assertIsNone(due([dict(self.item,status='COMPLETED')], {}, self.now))
        self.assertIsNone(due([dict(self.item,libraryId=None)], {}, self.now))


    def test_never_treat_a_partial_or_stale_search_as_unavailable(self):
        from media_pipeline import unavailable, INDEXERS
        proof = dict(searched=self.now, decisions=['quality_blocked'],
                     indexers={k: dict(complete=True, results=1) for k in INDEXERS})
        self.assertFalse(unavailable(proof, self.now))
        proof.update(session='search-session', eligible=False)
        for i, receipt in enumerate(proof['indexers'].values(), 1):
            receipt.update(contact=self.now, historyId=i)
        self.assertFalse(unavailable(proof, self.now))
        proof['candidates'] = []
        for name in INDEXERS:
            key = dict(source=name, indexerId=name, title='Rejected release', sizeBytes=1024)
            source = dict(key, session=proof['session'], candidateId=name)
            run = dict(session=proof['session'], id=name, count=1, sources=[source])
            proof['indexers'][name].update(indexerId=name, runs=[run])
            proof['candidates'].append(dict(key, autoEligible=False, autoDecisionCode='quality_blocked'))
        self.assertTrue(unavailable(proof, self.now))
        restored = dict(self.item, lastSearchAt='2026-12-20T00:00:00Z')
        self.assertIn('search', self.backlog([restored], {'other': proof}))
        for age, unverified in [(24 * HOUR - 1, False), (24 * HOUR, True), (-1, True), (0, False)]:
            with self.subTest(contact_age=age):
                proof['indexers']['altHUB']['contact'] = self.now - age
                self.assertEqual('search' in self.backlog([restored], {'e': proof}), unverified)
        self.assertFalse(unavailable(proof, self.now+24*HOUR))
        self.assertFalse(unavailable(dict(proof, eligible=True), self.now))
        self.assertFalse(unavailable(dict(proof, decisions=[]), self.now))
        proof['indexers']['altHUB']['complete'] = False
        self.assertIn('search', self.backlog([restored], {'e': proof}))
        self.assertFalse(unavailable(proof, self.now))
        del proof['indexers']['altHUB']
        self.assertFalse(unavailable(proof, self.now))


    def test_detect_retained_payloads_across_categories_without_following_links(self):
        from media_pipeline import retained_payloads
        from pathlib import Path
        import os
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            for category in ('Series', 'series', 'movie'):
                folder = base / category / 'download'
                folder.mkdir(parents=True)
                f = folder / 'payload.nzbfast-partial'
                f.write_bytes(b'partial')
                if category != 'movie':
                    os.utime(f, (100, 100))
            (base / 'extra').symlink_to(base / 'Series')
            count, files, _, oldest = retained_payloads(base, 500)
            self.assertEqual((count, files, oldest), (2, 2, 100))


unittest.main()
