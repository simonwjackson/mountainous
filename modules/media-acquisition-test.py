import json
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path

import media_acquisition as acquisition
from media_acquisition import INDEXERS, proof_complete


class Receipts(unittest.TestCase):
    def test_complete_run_does_not_prove_uncached_contact(self):
        legacy = dict(searched=100000, session='run',
                      indexers={name: dict(complete=True, results=0) for name in INDEXERS})
        self.assertFalse(proof_complete(legacy, 100000))




class Catalog:
    def __init__(self):
        self.db = sqlite3.connect(':memory:')
        self.db.executescript('''
            CREATE TABLE titles(id,library_id,name,facet,monitored,deleted_at,digital_release_date);
            INSERT INTO titles VALUES ('s','family','Cat','series',1,NULL,NULL);
            CREATE TABLE title_external_ids(title_id,source,external_id);
            INSERT INTO title_external_ids VALUES ('s','tvdb','123');
            CREATE TABLE episodes(id,title_id,season_number,episode_number,monitored,air_date);
            CREATE TABLE wanted_items(id,title_id,episode_id,status);
            CREATE TABLE indexers(id INTEGER PRIMARY KEY,name,is_enabled DEFAULT 1,
                enable_auto_search DEFAULT 1,disabled_until);
            CREATE TABLE indexer_system_backoffs(indexer_id,disabled_until);
            CREATE TABLE IndexerStatus(ProviderId,DisabledTill);
            CREATE TABLE History(Id INTEGER PRIMARY KEY,IndexerId,Date,Data,EventType,Successful);
            CREATE TABLE indexer_search_runs(indexer_id,created_at,scope_key,search_session_id,
                completion_state,result_count,retry_at,id INTEGER PRIMARY KEY);
            CREATE TABLE indexer_search_run_candidate_sources(run_id,source_id,search_session_id);
            CREATE TABLE indexer_search_candidate_sources(id,candidate_id,indexer_id,source);
            CREATE TABLE indexer_search_candidates(id,title,size_bytes);
            CREATE TABLE pending_releases(wanted_item_id,status);
            CREATE TABLE download_submissions(title_id,episode_id,submitted_at,tracked_state);
            CREATE TABLE file_episode_map(episode_id,file_id,role);
            CREATE TABLE media_files(id,title_id,role);
        ''')
        self.db.executemany('INSERT INTO indexers(name) VALUES (?)', [(n,) for n in INDEXERS])
        self.cache = '0'
        self.retry = None
        self.results = []
        self.raw_count = None
        self.link_session = None
        self.run_sources = None
        self.searches = []
        self.limits = []
        self.queued = []
        self.now = int(time.time())

    def add(self, n, status='wanted'):
        episode = f'e{n}'
        self.db.execute("INSERT INTO episodes VALUES (?,'s','1',?,1,'2020-01-01')", (episode, str(n)))
        self.db.execute("INSERT INTO wanted_items VALUES (?,'s',?,?)", (str(n), episode, status))
        return dict(id=str(n), libraryId='family', titleId='s', episodeId=episode,
                    seasonNumber='1', status=status.upper(), lastSearchAt=None)

    def query(self, db, sql, args=()):
        return self.db.execute(sql, args).fetchall()

    def graphql(self, query, variables):
        n = variables['i']['episode']
        self.searches.append(n)
        self.limits.append(variables['i'].get('limit'))
        for i in range(1, 4):
            data = dict(tvdbId='123', queryType='tvsearch', season='1', episode=n,
                        cached=self.cache if i == 3 else '0')
            self.db.execute("INSERT INTO History VALUES(NULL,?,datetime(?,'unixepoch'),?,2,1)",
                            (i, self.now, json.dumps(data)))
            sources = self.results if self.run_sources is None else self.run_sources
            sources = [c for c in sources if c.get('indexerId', '1') == str(i)]
            session = str(len(self.searches))
            run = self.db.execute("""INSERT INTO indexer_search_runs VALUES
                (?,datetime(?,'unixepoch'),?,?,'complete',?,NULL,NULL)""",
                (i, self.now, f's:series:episode:1:{n}:3', session,
                 len(sources) if self.raw_count is None else self.raw_count)).lastrowid
            for j, c in enumerate(sources):
                key = f'{run}-{j}'
                self.db.execute('INSERT INTO indexer_search_candidates VALUES (?,?,?)',
                                (key, c['title'], c.get('sizeBytes', 101)))
                self.db.execute('INSERT INTO indexer_search_candidate_sources VALUES (?,?,?,?)',
                                (key, key, i, INDEXERS[i-1] + ' (newznab)'))
                self.db.execute('INSERT INTO indexer_search_run_candidate_sources VALUES (?,?,?)',
                                (run, key, self.link_session or session))
        if self.retry:
            self.db.execute("""UPDATE indexer_search_runs SET retry_at=datetime(?, 'unixepoch'),
                completion_state='quota' WHERE indexer_id=3""", (self.retry,))
        return {'searchReleases': self.results}


    def mutate(self, field, input_type, value, selection):
        self.queued.append(value)
        return dict(status="QUEUED", jobId="job")


class Walk(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.api = Catalog()
        self.addCleanup(self.api.db.close)
        self.bad = {}

    def cycle(self, rows, allow=False):
        return acquisition.run(self.api, rows, self.bad, self.api.now, allow,
                               self.root, self.api.query, lambda: True)

    def test_actual_contacts_and_empty_decision(self):
        proof = self.cycle([self.api.add(1)])['1']
        self.assertTrue(proof_complete(proof, self.api.now + 86399))
        self.assertFalse(proof_complete(proof, self.api.now + 86400))
        self.assertEqual(proof['decisions'], ['no_results'])
        self.api.cache = '1'
        partial = self.cycle([self.api.add(2)])['2']
        self.assertFalse(proof_complete(partial, self.api.now))
        self.assertIn('partial-search', self.bad)


    def test_restart_with_partial_receipts_walks_555_before_retry(self):
        rows = [self.api.add(n) for n in range(1, 556)]
        self.api.cache = '1'
        initial = self.api.now
        for _ in range(111):
            self.cycle(rows)
            self.api.now += 120
        self.assertEqual(len(set(self.api.searches)), 555)
        self.assertLess(self.api.now - initial, 86400)


    def test_eligible_decision_cannot_authorize_a_second_search(self):
        rows = [self.api.add(1, 'completed'), self.api.add(2), self.api.add(3)]
        self.api.results = [dict(indexerId='1', sizeBytes=101, source='NZBGeek (newznab)', title='Cat', autoEligible=True,
                                 autoDecisionCode='eligible')]
        hold = dict(libraryId='family', titleId='s', episodeId='e2', eventId='confirmed')
        (self.root / 'deletion-holds.json').write_text(json.dumps([hold]))
        evidence = self.cycle(rows, True)
        self.assertEqual(evidence['1']['hold'], 'completed-unmapped')
        self.assertEqual(evidence['2']['hold'], 'intentional-deletion')
        self.assertEqual(self.api.queued, [])
        self.assertNotIn("submission", evidence["3"])
        self.assertIn("submission", self.bad)

    def test_legacy_flags_are_unknown_and_verify_survives_retry(self):
        rows = [self.api.add(1), self.api.add(2)]
        legacy = dict(eligible=True, decisions=['eligible'], retryAt=self.api.now + 1,
                      indexers={name: dict(complete=True) for name in INDEXERS})
        acquisition.save(self.root / 'evidence.json', {'1': legacy})
        self.cycle(rows[:1])
        self.assertNotIn('submission', self.bad)
        self.assertIn('unknown', self.bad['partial-search'])
        self.assertFalse(acquisition.unavailable(legacy, self.api.now))
        legacy.update(submission='verify', retryAt=0)
        acquisition.save(self.root / 'evidence.json', {'1': legacy})
        self.api.results = [dict(indexerId='1', sizeBytes=101, source='NZBGeek (newznab)', title='Cat',
                                 autoEligible=True, autoDecisionCode='eligible')]
        self.bad.clear()
        evidence = self.cycle(rows, True)
        self.assertEqual(evidence['1'], legacy)
        self.assertIn('Lost queue response', self.bad['submission'])
        self.assertIn('Eligible', self.bad['submission'])
        self.assertEqual(self.api.searches, ['2'])
        self.assertEqual(self.api.queued, [])
        del evidence['2']['indexers'][INDEXERS[0]]['contact']
        acquisition.save(self.root / 'evidence.json', evidence)
        self.bad.clear()
        self.cycle(rows[1:])
        self.assertNotIn('Eligible', self.bad['submission'])
        self.assertIn('unknown', self.bad['partial-search'])

    def test_missing_session_and_external_errors_are_sanitized(self):
        def broken(*args):
            raise ValueError('private')

        self.api.graphql = lambda *args: {'searchReleases': []}
        self.assertEqual(self.cycle([self.api.add(1)])['1']['error'], 'missing-session')
        self.api.graphql = broken
        self.assertEqual(self.cycle([self.api.add(2)])['2']['error'], 'search-failed')
        for name in ('acquisition.jsonl', 'evidence.json'):
            self.assertNotIn('private', (self.root / name).read_text())

    def test_session_errors_retain_provider_cooldown(self):
        rows = [self.api.add(1), self.api.add(2)]
        self.api.retry = self.api.now + 7200
        self.api.db.execute('''CREATE TRIGGER split AFTER INSERT ON indexer_search_runs
            WHEN NEW.indexer_id=2 BEGIN UPDATE indexer_search_runs SET search_session_id='private'
            WHERE id=NEW.id; END''')
        proof = self.cycle(rows)['1']
        self.assertEqual(proof['error'], 'competing-sessions')
        self.assertEqual(proof['retryAt'], self.api.retry)
        self.assertEqual(self.api.searches, ['1'])
        self.assertNotIn('private', (self.root / 'acquisition.jsonl').read_text())

    def test_system_backoff_prevents_even_the_first_attempt(self):
        rows = [self.api.add(1), self.api.add(2)]
        until = self.api.now + 90
        self.api.db.execute("INSERT INTO indexer_system_backoffs VALUES(2,datetime(?,'unixepoch'))", (until,))
        self.cycle(rows)
        self.assertEqual(self.api.searches, [])
        self.assertFalse((self.root / 'acquisition.jsonl').exists())
        self.assertFalse((self.root / 'evidence.json').exists())
        self.assertIn(str(until), self.bad['indexer-backoff'])
        self.api.now = until
        self.bad['altHUB'] = 'No recent contact'
        self.cycle(rows)
        self.assertEqual(self.api.searches, ['1', '2'])

    def test_lost_reply_rechecks_both_services_before_next_title(self):
        rows = [self.api.add(1), self.api.add(2)]
        until = self.api.now + 120
        original = self.api.graphql

        def lost(*args):
            original(*args)
            self.api.db.execute("UPDATE indexers SET disabled_until=datetime(?,'unixepoch') WHERE id=1",
                                (until - 30,))
            self.api.db.execute("INSERT INTO IndexerStatus VALUES(2,datetime(?,'unixepoch'))", (until,))
            raise TimeoutError()

        self.api.graphql = lost
        evidence = self.cycle(rows)
        self.assertEqual(self.api.searches, ['1'])
        self.assertEqual(evidence['1']['error'], 'search-failed')
        self.assertIn(str(until), self.bad['indexer-backoff'])
        self.api.graphql = original
        self.api.db.execute('DELETE FROM IndexerStatus')
        self.bad.clear()
        self.cycle(rows)
        self.assertIn(str(until - 30), self.bad['indexer-backoff'])
        self.api.db.execute('UPDATE indexers SET enable_auto_search=0 WHERE id=1')
        self.api.db.execute("INSERT INTO IndexerStatus VALUES(1,'2099-01-01 00:00:00')")
        self.cycle(rows)
        self.assertEqual(self.api.searches, ['1', '2'])

    def test_unknown_cooldown_has_one_safe_snapshot_not_attempts(self):
        rows = [self.api.add(1)]
        snapshot = self.root / 'indexer-backoff.json'
        for sql in ["UPDATE indexers SET enable_auto_search=NULL WHERE id=1",
                    "UPDATE indexers SET enable_auto_search=1; INSERT INTO IndexerStatus VALUES(1,'private')",
                    'DELETE FROM IndexerStatus; DROP TABLE indexer_system_backoffs']:
            self.api.db.executescript(sql)
            self.bad.clear()
            self.assertEqual(self.cycle(rows), {})
            self.assertIn('unknown', self.bad['indexer-backoff'])
            self.assertIn('partial-search', self.bad)
            self.assertEqual(json.loads(snapshot.read_text()),
                             {'at': self.api.now, 'error': 'cooldown-unknown'})
            self.assertNotIn('private', str(self.bad))
            self.assertEqual(list(self.root.iterdir()), [snapshot])
            self.api.now += 120
        self.assertEqual(self.api.searches, [])

    def test_quota_gates_all_searches_until_reset(self):
        rows = [self.api.add(1), self.api.add(2)]
        self.api.retry = self.api.now + 7200
        self.cycle(rows)
        self.api.now += 3700
        self.cycle(rows)
        self.assertEqual(self.api.searches, ['1'])
        self.api.now = self.api.retry
        self.api.retry = None
        self.cycle(rows)
        self.assertEqual(self.api.searches, ['1', '2', '1'])


    def test_malformed_holds_and_shared_catalog_identity_block_queue_only(self):
        rows = [self.api.add(1)]
        self.api.results = [dict(indexerId='1', sizeBytes=101, source='NZBGeek (newznab)', title='Cat', autoEligible=True,
                                 autoDecisionCode='eligible')]
        path = self.root / 'deletion-holds.json'
        path.write_text('[{}]')
        self.assertEqual(self.cycle(rows, True)['1']['hold'], 'invalid-deletion-holds')
        path.write_text('[]')
        self.api.db.executescript('''
            INSERT INTO titles VALUES ('other','simon','Cat','series',1,NULL,NULL);
            INSERT INTO title_external_ids VALUES ('other','tvdb','123');
        ''')
        self.api.now += 19 * 3600
        self.assertEqual(self.cycle(rows, True)['1']['hold'], 'multiple-owners')
        self.assertEqual(len(self.api.searches), 2)
        self.assertEqual(self.api.queued, [])

    def test_rejection_retains_source_and_decision_without_queue(self):
        self.api.results = [dict(indexerId='1', sizeBytes=101, source='NZBGeek (newznab)', title='Dog', autoEligible=False,
                                 autoDecisionCode='title_mismatch')]
        proof = self.cycle([self.api.add(1)], True)['1']
        self.assertEqual(proof['candidates'], self.api.results)
        self.assertTrue(acquisition.unavailable(proof, self.api.now))
        self.assertEqual(self.api.queued, [])


    def test_foreign_or_nonprimary_mapping_is_a_conflict_without_shared_ids(self):
        rows = [self.api.add(n) for n in range(1, 5)]
        self.api.db.executescript('''
            INSERT INTO media_files VALUES ('a','other','primary'), ('b','s','primary'),
                ('c','s','extra'), ('d','s','primary');
            INSERT INTO file_episode_map VALUES ('e1','a','primary'), ('e2','b','additional'),
                ('e3','c','primary'), ('e4','d','primary');
        ''')
        evidence = self.cycle(rows, True)
        self.assertEqual([evidence[r['id']]['hold'] for r in rows],
                         ['scope-conflict'] * 3 + ['already-mapped'])
        self.assertIn('scope-hold', self.bad)


    def test_inconsistent_or_unassessed_candidates_are_not_decisions(self):
        for n, (code, eligible) in enumerate([('title_mismatch', True), ('eligible', False),
                                               ('new_code', False), ('title_mismatch', None),
                                               (None, False)], 1):
            with self.subTest(code=code, eligible=eligible):
                self.api.results = [dict(indexerId='1', sizeBytes=101, source='NZBGeek (newznab)', title='Dog', autoEligible=eligible,
                                         autoDecisionCode=code)]
                proof = self.cycle([self.api.add(n)])[str(n)]
                self.assertFalse(proof_complete(proof, self.api.now))
                self.assertFalse(acquisition.unavailable(proof, self.api.now))
                self.assertIn('error', proof)

    def test_nonempty_runs_without_candidates_do_not_prove_no_results(self):
        self.api.raw_count = 1
        proof = self.cycle([self.api.add(1)])['1']
        self.assertFalse(acquisition.unavailable(proof, self.api.now))
        self.assertNotIn('no_results', proof.get('decisions', []))


    def test_retry_appends_evidence_after_failed_attempt(self):
        rows = [self.api.add(1)]
        self.api.raw_count = 3
        self.cycle(rows)
        path = self.root / 'acquisition.jsonl'
        initial = path.read_bytes()
        self.api.raw_count = 0
        self.api.now += 3600
        self.cycle(rows)
        self.assertTrue(path.read_bytes().startswith(initial))
        start, error, retry, result = map(json.loads, path.read_text().splitlines())
        self.assertEqual(start['attemptId'], error['attemptId'])
        self.assertEqual(error['error'], 'count-mismatch')
        self.assertEqual(error['retryAt'], retry['attempt'])
        self.assertEqual(retry['attemptId'], result['attemptId'])
        self.assertNotEqual(result['attemptId'], error['attemptId'])
        self.assertEqual(result['decisions'], ['no_results'])


    def test_measures_links_even_when_api_count_differs(self):
        candidate = dict(indexerId='1', source='NZBGeek (newznab)', title='Cat', sizeBytes=101,
                         autoEligible=False, autoDecisionCode='quality_blocked')
        self.api.raw_count = 2  # per provider
        self.api.results = [dict(candidate, title=str(n)) for n in range(5)]
        self.api.run_sources = [candidate]
        proof = self.cycle([self.api.add(1)])['1']
        self.assertEqual(proof['candidateCounts'], dict(declared=6, api=5, persisted=1))
        self.assertNotIn('sources', proof['indexers'][INDEXERS[0]]['runs'][0])
        self.assertIn('api-count-gap: 1', self.bad['partial-search'])
        self.api.results.append(candidate)
        self.api.run_sources = []
        proof = self.cycle([self.api.add(2)])['2']
        self.assertEqual(proof['candidateCounts'], dict(declared=6, api=6, persisted=0))
        self.assertIn('run-link-gap: 1', self.bad['partial-search'])
        self.assertFalse(acquisition.unavailable(proof, self.api.now))
        self.assertEqual(self.api.searches, ['1', '2'])

    def test_full_window_still_requires_every_identity(self):
        self.api.results = [dict(indexerId='1', source='NZBGeek (newznab)', title=str(n), sizeBytes=101,
                                 autoEligible=True, autoDecisionCode='eligible') for n in range(51)]
        proof = self.cycle([self.api.add(1)])['1']
        self.assertEqual(self.api.limits, [200])
        self.assertTrue(proof_complete(proof, self.api.now))
        del proof['candidates'][0]['indexerId']
        self.assertEqual(acquisition.unknown_reason(proof), 'missing-indexer-id')
        self.assertEqual(acquisition.report_state(proof, self.api.now), 'unknown')
        self.assertEqual(acquisition.unknown_reason(dict(error='count-mismatch')), 'counts-unmeasured')

    def test_truncated_corpus_is_not_unavailable(self):
        self.api.raw_count = 100
        self.api.results = [dict(source='unrelated', title='Dog', autoEligible=False,
                                 autoDecisionCode='title_mismatch')]
        proof = self.cycle([self.api.add(1)])['1']
        self.assertFalse(acquisition.unavailable(proof, self.api.now))


    def test_equal_totals_do_not_prove_identity(self):
        original = dict(indexerId='1', source='NZBGeek (newznab)', sizeBytes=101,
                        title='Dog', autoEligible=False, autoDecisionCode='title_mismatch')
        other = dict(original, indexerId='2', source='altHUB (newznab)', title='Cat')
        self.api.run_sources = [original, other]
        for n, replacement in enumerate([dict(original, source='Unknown'), dict(original, title='Pig'),
                                         dict(original, sizeBytes=102), dict(original, indexerId='2'),
                                         other, original], 1):
            with self.subTest(replacement=replacement):
                self.api.results = [replacement, other]
                if replacement == original:
                    self.api.link_session = 'different'
                proof = self.cycle([self.api.add(n)])[str(n)]
                self.assertEqual(proof['error'], 'identity-mismatch')
                self.assertFalse(acquisition.unavailable(proof, self.api.now))


    def test_duplicate_identity_is_not_proof_even_when_counts_match(self):
        release = dict(indexerId='1', source='NZBGeek (newznab)', sizeBytes=101,
                       title='Dog', autoEligible=False, autoDecisionCode='title_mismatch')
        self.api.results = [release, release]
        proof = self.cycle([self.api.add(1)])['1']
        self.assertFalse(acquisition.unavailable(proof, self.api.now))

    def test_saved_multi_provider_proof_rechecks_identity(self):
        release = dict(indexerId='1', source='NZBGeek (newznab)', sizeBytes=101,
                       title='Dog', autoEligible=False, autoDecisionCode='title_mismatch')
        self.api.results = [release, dict(release, indexerId='2', source='altHUB (newznab)', title='Cat')]
        self.cycle([self.api.add(1)])
        proof = json.loads((self.root / 'evidence.json').read_text())['1']
        self.assertTrue(acquisition.unavailable(proof, self.api.now))
        proof['candidates'][0]['title'] = 'Changed'
        self.assertFalse(acquisition.unavailable(proof, self.api.now))


if __name__ == '__main__':
    unittest.main()
