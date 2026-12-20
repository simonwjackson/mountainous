import unittest
from media_pipeline import classify, due, epoch, HOUR


class Pipeline(unittest.TestCase):
    now = epoch('2026-12-19T00:00:00Z')
    item = dict(id='e', titleId='show', episodeId='episode', libraryId='family',
                seasonNumber='2', status='WANTED', lastSearchAt=None,
                latestReleaseDecision=dict(decisionCode='eligible', releaseTitle='NZB',
                                           createdAt='2026-12-10T00:00:00Z'))

    def test_failed_submission_is_not_a_missed_grab(self):
        result = classify([self.item], {('show','nzb'): 'failed'}, self.now)
        self.assertEqual(result['failed'], [self.item])
        self.assertEqual(result['grab'], [])
        self.assertEqual(classify([self.item], {}, self.now)['grab'], [self.item])

    def test_strict_boundary(self):
        r = dict(self.item, lastSearchAt='2026-12-18T00:00:00Z')
        self.assertEqual(classify([r], {}, self.now)['search'], [r])
        self.assertFalse(classify([r], {}, self.now-1)['search'])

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
        self.assertTrue(unavailable(proof, self.now))
        self.assertFalse(unavailable(proof, self.now+24*HOUR))
        self.assertFalse(unavailable(dict(proof, eligible=True), self.now))
        self.assertFalse(unavailable(dict(proof, decisions=[]), self.now))
        proof['indexers']['altHUB']['complete'] = False
        self.assertFalse(unavailable(proof, self.now))
        del proof['indexers']['altHUB']
        self.assertFalse(unavailable(proof, self.now))


unittest.main()
