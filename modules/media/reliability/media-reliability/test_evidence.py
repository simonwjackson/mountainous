import json
import sqlite3
import unittest

from evidence import Evidence


class EvidenceTest(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.events = Evidence(self.db)

    def test_publication_is_not_receipt_and_overdue_survives_resolution(self):
        self.events.faults(100, {'worker'}, {})
        self.events.faults(120, {'worker'}, {'worker': 'agent-abc'}, onsets={'agent-abc': 100})
        self.assertEqual(self.events.pending(), {'agent-abc'})
        self.events.faults(160, set(), {})
        self.events.receive(999, [{'sequence_id': 'agent-other', 'time': 120}])
        self.assertFalse(self.events.breaches(999))
        self.assertEqual(self.events.breaches(1001), {'worker'})
        self.events.receive(1010, [dict(sequence_id='agent-abc', time=118)])
        self.assertFalse(self.events.pending())
        self.assertEqual(self.events.breaches(1011), {'worker'})

    def test_restart_does_not_replenish_budget(self):
        for at in (100, 401):
            self.assertTrue(Evidence(self.db).reserve('timer', at))
        self.assertFalse(Evidence(self.db).reserve('timer', 801))
        self.assertTrue(Evidence(self.db).reserve('timer', 3701))

    def test_seven_whole_days_require_request_and_continuous_observation(self):
        day = 86400
        proof = json.dumps(dict(monitored=True, searches=1, fetches=1, grabs=1, provider='fixture',
                                importStatus='COMPLETED', item='i', job='j', title='t', size=100, sha256='ab'*32))
        for i in range(7):
            start = i * day
            self.db.execute('insert into requests values(?,?,?,?)', (start, start, start + 90, proof))
            self.db.executemany("insert into samples values(?,'[]')", [(start + n,) for n in range(0, day, 120)])
        self.assertEqual(self.events.sample(7 * day, set()), 7)
        self.db.execute('delete from samples where at=?', (4 * day + 120,))
        self.assertEqual(self.events.sample(7 * day + 60, set()), 2)
        self.db.execute('delete from requests where day=?', (6 * day,))
        self.assertEqual(self.events.sample(7 * day + 120, set()), 0)

    def test_real_publication_before_next_monitor_tick_is_receivable(self):
        self.events.faults(110, {'import'}, {'import': 'agent-123'}, onsets={'agent-123': 103})
        self.events.receive(115, [dict(sequence_id='agent-123', time=105)])
        self.assertFalse(self.events.pending())

    def test_message_before_fault_is_not_a_receipt(self):
        self.events.faults(1000, {'worker'}, {'worker': 'agent-old'})
        self.events.receive(1010, [dict(sequence_id='agent-old', time=500)])
        self.assertEqual(self.events.pending(), {'agent-old'})

    def test_missing_publication_onset_cannot_credit_receipt_or_reset_deadline(self):
        publication = {'import': 'agent-xyz'}
        self.events.faults(1100, {'import'}, publication, onsets={})
        self.events.receive(1110, [dict(sequence_id='agent-xyz', time=1105)])
        self.assertEqual(self.events.pending(), {'agent-xyz'})
        self.events.faults(1120, {'import'}, publication, onsets={'agent-xyz': 200})
        self.assertEqual(self.events.breaches(1120), {'import'})

    def test_old_direct_grab_does_not_count_as_automatic(self):
        self.db.execute('insert into requests values(0,60,150,?)', ('{"job":"direct"}',))
        self.db.executemany("insert into samples values(?,'[]')", [(n,) for n in range(0, 86400, 120)])
        self.assertEqual(self.events.sample(86400, set()), 0)
