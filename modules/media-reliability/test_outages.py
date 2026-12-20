import sqlite3
import tempfile
import unittest
from pathlib import Path

from evidence import Evidence
from outages import collect, deliver


EXIT = '98e322203f7a4ed290d09fe03c09fe15'
FAILED = 'be02cf6855d2428ba40df7e9d022f03d'
STARTED = '39f53479d3a045ac8e11786248231fbf'


def event(at, kind, boot='a', unit='transmission'):
    return dict(__CURSOR=f'{boot}:{unit}:{at}:{kind}', __REALTIME_TIMESTAMP=str(at * 1000000),
                _BOOT_ID=boot * 32, _PID='1', UNIT=unit + '.service', MESSAGE_ID=kind,
                EXIT_CODE='dumped', EXIT_STATUS='11')


class Outages(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.path = Path(root.name) / 'ledger.db'
        self.open()

    def open(self):
        self.events = Evidence(sqlite3.connect(self.path))
        self.addCleanup(self.events.db.close)

    def test_crash_between_healthy_samples(self):
        self.events.sample(1797751150, set())
        rows = [dict(event(1797751176, EXIT), EXIT_CODE='killed', EXIT_STATUS='9'),
                dict(event(1797751176, 'd9b373ed55a64feb8242e02dbe79a49c'), UNIT_RESULT='signal'),
                event(1797751206, STARTED)]
        collect(self.events.db, 1797751210, lambda *_: rows)
        self.events.faults(1797751210, set(), {})
        self.assertEqual(self.events.db.execute('select link,onset,resolved from incidents').fetchall(),
                         [('transmission', 1797751176, 1797751206)])

    def test_healthy_poll_cannot_determine_restart_across_boot(self):
        collect(self.events.db, 1100, lambda *_: [event(1000, FAILED)])
        self.events.faults(1200, set(), {})
        self.assertEqual(self.events.db.execute('select resolved from incidents').fetchone(), (None,))
        self.open()
        collect(self.events.db, 1700, lambda *_: [event(1000, FAILED), event(1400, STARTED, 'b')])
        self.assertEqual(self.events.db.execute('select onset,resolved from incidents').fetchall(), [(1000, 1400)])

    def test_missed_polls_delivery_and_exact_receipt_survive_replay(self):
        rows = [event(105, FAILED, unit='scryer'), event(130, STARTED, unit='scryer')]
        collect(self.events.db, 100, lambda *_: [])
        self.open()
        collect(self.events.db, 800, lambda *_: rows)
        deliver(self.events, 801, self)
        self.open()
        collect(self.events.db, 840, lambda *_: [])
        deliver(self.events, 841, self)
        self.assertEqual(self.sent, ['unzen media: scryer'])
        self.assertEqual(self.events.pending(), {'agent-outage'})
        self.events.receive(850, [dict(sequence_id='agent-outage', time=801)])
        self.assertFalse(self.events.breaches(1100))
        self.assertEqual(self.events.db.execute('select onset,resolved,published,receipt from incidents').fetchall(),
                         [(105, 130, 801, 850)])

    def send(self, title, body):
        self.sent = getattr(self, 'sent', []) + [title]
        return 'agent-outage'

    def test_already_published_service_incident_is_not_sent_again(self):
        self.events.faults(120, {'transmission'}, {'transmission': 'agent-worker'})
        rows = [event(100, FAILED), event(130, STARTED)]
        for now in (140, 160):
            collect(self.events.db, now, lambda *_: rows)
            deliver(self.events, now, self)
        self.assertFalse(hasattr(self, 'sent'))
        self.assertEqual(self.events.db.execute('select onset,resolved,seq from incidents').fetchall(),
                         [(100,130,'agent-worker')])

    def test_start_without_failure_and_clean_stop_are_not_crashes(self):
        rows = [event(100, STARTED), dict(event(110, EXIT), EXIT_CODE='killed', EXIT_STATUS='15'),
                event(120, STARTED, 'b')]
        collect(self.events.db, 140, lambda *_: rows)
        self.assertFalse(self.events.db.execute('select 1 from incidents').fetchone())

    def test_overflow_does_not_advance_checkpoint(self):
        with self.assertRaises(ValueError):
            collect(self.events.db, 500, lambda *_: [event(100, EXIT)] * 257)
        self.assertFalse(self.events.db.execute('select * from journal_progress').fetchall())

    def test_worker_snapshot_after_recovery_preserves_actual_edges(self):
        collect(self.events.db, 140, lambda *_: [event(100, EXIT), event(130, STARTED)])
        self.events.faults(140, {'transmission'}, {'transmission': 'agent-worker'},
                           onsets={'agent-worker': 120})
        deliver(self.events, 140, self)
        self.assertFalse(hasattr(self, 'sent'))
        self.assertEqual(self.events.db.execute('select onset,resolved,seq from incidents').fetchall(),
                         [(100,130,'agent-worker')])

    def test_backfill_must_not_borrow_a_later_incident_publication(self):
        self.events.faults(400, {'transmission'}, {'transmission': 'later'})
        collect(self.events.db, 410, lambda *_: [event(100, FAILED), event(130, STARTED)])
        self.assertEqual(self.events.db.execute('select onset,resolved,seq from incidents order by onset').fetchall(),
                         [(100,130,None), (400,None,'later')])
