import json
import os
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import history
import watch
from evidence import Evidence


class History(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.path = self.root / 'status.json'
        self.ok = dict(version=1, checkedAt=100, state='ok', protectedKeys=2,
                       missingKeys=0, identityDrift=0)
        self.write()
        self.active = self.enterContext(patch('watch.active', return_value=True))
        self.service = self.enterContext(patch('history.subprocess.check_output', return_value=
            'ActiveState=inactive\nResult=success\nLoadState=loaded\n'))
        self.enterContext(patch.object(history, 'ROOT', self.root))

    def write(self, **changes):
        self.path.write_text(json.dumps(self.ok | changes))
        self.path.chmod(0o600)

    def onset(self, now=200):
        return history.fault_since(now, self.active)

    def test_freshness_and_units(self):
        self.assertIsNone(self.onset(2200))
        self.assertEqual(self.onset(2300), 2201)
        self.assertEqual(self.onset(99), 99)
        self.active.assert_called_with('media-history-watch.timer')
        self.active.return_value = False
        self.assertEqual(self.onset(), 200)
        self.active.return_value = True
        for result in ('timeout', 'exit-code'):
            self.service.return_value = f'LoadState=loaded\nActiveState=failed\nResult={result}\n'
            self.assertEqual(self.onset(), 200)
        self.service.side_effect = OSError('private')
        self.assertEqual(self.onset(), 200)

    def test_unsafe_or_invalid(self):
        for changes in (dict(version=True), dict(checkedAt=True), dict(state='private'),
                        dict(missingKeys=1), dict(identityDrift=-1), dict(protectedKeys=0),
                        dict(state='alert'), dict(state='alert', missingKeys=3), dict(extra='private')):
            self.write(**changes)
            self.assertEqual(self.onset(), 200)
        for bad in ('{', ' ' * 4096 + json.dumps(self.ok), '{"state":"alert",' + json.dumps(self.ok)[1:]):
            self.path.write_text(bad)
            self.assertEqual(self.onset(), 200)
        self.write()
        self.root.chmod(0o755)
        self.assertEqual(self.onset(), 200)
        self.root.chmod(0o700)
        self.path.chmod(0o644)
        self.assertEqual(self.onset(), 200)
        self.write()
        target = self.path.rename(self.root / 'target')
        self.assertEqual(self.onset(), 200)
        self.path.symlink_to(target)
        self.assertEqual(self.onset(), 200)
        self.path.unlink()
        os.link(target, self.path)
        self.assertEqual(self.onset(), 200)

    def test_alert_and_unknown(self):
        self.service.return_value = 'LoadState=loaded\nActiveState=failed\nResult=exit-code\n'
        for key in ('missingKeys', 'identityDrift'):
            self.write(state='alert', **{key: 1})
            self.assertEqual(self.onset(), 100)
        self.path.write_text('{"version":1,"checkedAt":110,"state":"unknown"}')
        self.assertEqual(self.onset(), 110)

    def activating(self):
        self.enterContext(patch('history.monotonic', return_value=200))
        def advance(seconds):
            history.monotonic.return_value += seconds
        self.sleep = self.enterContext(patch('history.sleep', side_effect=advance))
        self.service.return_value = ('LoadState=loaded\nActiveState=activating\nResult=success\n'
                                     'ExecMainStartTimestampMonotonic=190000000\n')

    def test_overlap_bounded_by_actual_service_start(self):
        self.activating()
        self.assertIs(self.onset(), history.PENDING)  # previous ok, before unknown
        self.path.write_text('{"version":1,"checkedAt":190,"state":"unknown"}')
        self.assertIs(self.onset(), history.PENDING)
        self.active.return_value = False
        self.assertEqual(self.onset(), 190)
        self.active.return_value = True
        history.monotonic.return_value = 280
        self.assertEqual(self.onset(), 190)
        self.write(checkedAt=199)
        self.assertEqual(self.onset(), 200)
        self.write(state='alert', missingKeys=1)
        self.assertEqual(self.onset(), 100)

    def test_finished_between_status_and_service_reads(self):
        unknown = dict(version=1, checkedAt=190, state='unknown')
        self.enterContext(patch('history.time', return_value=200))
        with patch('history.read_status', side_effect=[unknown, self.ok | dict(checkedAt=199)]):
            self.assertIsNone(self.onset())
        with patch('history.read_status', side_effect=[unknown, self.ok]):
            self.assertEqual(self.onset(), 190)  # older success is not completion
        with patch('history.read_status', return_value=unknown):
            self.assertEqual(self.onset(), 190)

    def monitor_fixture(self):
        events = Evidence(sqlite3.connect(':memory:'))
        notify = Mock()
        notify.send.return_value = 'seq'
        self.enterContext(patch.dict(os.environ, MEDIA_HISTORY_WATCH='0'))
        self.enterContext(patch('watch.pipeline', side_effect=lambda *_: (set(), {}, {})))
        self.enterContext(patch('watch.replay_resolved'))
        self.enterContext(patch('watch.outages.collect', return_value=False))
        self.enterContext(patch('watch.outages.deliver'))
        self.enterContext(patch('watch.jobs_with_deadline'))
        self.enterContext(patch('watch.sqlite3.connect'))
        self.enterContext(patch('watch.refresh.observe', return_value=[]))
        self.enterContext(patch('watch.poll'))
        self.enterContext(patch('watch.collect_request', return_value=True))
        output = self.enterContext(patch('builtins.print'))
        return events, notify, output

    def test_overlap_completes_in_next_second_without_dirty_sample(self):
        events, notify, _ = self.monitor_fixture()
        os.environ['MEDIA_HISTORY_WATCH'] = '1'
        finished = self.service.return_value
        self.activating()
        self.path.write_text('{"version":1,"checkedAt":200,"state":"unknown"}')
        def finish(seconds):
            self.service.return_value = finished
            self.write(checkedAt=201)
            clock.return_value = 201
        self.sleep.side_effect = finish
        with patch('history.time', return_value=200) as clock:
            watch.monitor(events, 200, '', notify)
        self.sleep.assert_called_once_with(0.1)
        notify.send.assert_not_called()
        self.assertEqual(events.db.execute('select faults from samples').fetchall(), [('[]',)])

    def test_overlap_cannot_reuse_old_ok_or_future_result(self):
        finished = self.service.return_value
        self.activating()
        running = self.service.return_value
        for checked in (100, 202):
            self.service.side_effect = [running, finished]
            self.sleep.side_effect = lambda _: self.write(checkedAt=checked)
            self.write()
            with patch('history.time', return_value=201):
                self.assertIsNotNone(self.onset())

    def test_overlap_then_interruption_then_retry(self):
        events, notify, output = self.monitor_fixture()
        os.environ['MEDIA_HISTORY_WATCH'] = '1'
        finished = self.service.return_value
        self.activating()
        self.path.write_text('{"version":1,"checkedAt":190,"state":"unknown"}')
        watch.monitor(events, 200, '', notify)
        notify.send.assert_not_called()
        self.assertIsNone(events.db.execute('select onset from incidents').fetchone())
        self.assertNotEqual(events.db.execute('select faults from samples').fetchone(), ('[]',))
        self.assertGreater(self.sleep.call_count, 0)
        self.assertLessEqual(history.monotonic.return_value, 202)
        running = self.service.return_value
        self.service.return_value = 'LoadState=loaded\nActiveState=failed\nResult=signal\n'
        watch.monitor(events, 260, '', notify)
        notify.send.assert_called_once()
        self.service.return_value = running
        self.write(checkedAt=300)
        watch.monitor(events, 320, '', notify)
        self.assertEqual(events.db.execute('select onset,resolved from incidents').fetchall(), [(190, None)])
        self.service.return_value = finished
        watch.monitor(events, 380, '', notify)
        self.assertEqual(events.db.execute('select onset,resolved from incidents').fetchall(), [(190, 380)])

    def test_monitor_opt_in_onset_privacy_and_recovery(self):
        events, notify, output = self.monitor_fixture()
        self.write(state='alert', missingKeys=1)
        watch.monitor(events, 150, '', notify)
        self.service.assert_not_called()
        notify.send.assert_not_called()
        os.environ['MEDIA_HISTORY_WATCH'] = '1'
        watch.monitor(events, 200, '', notify)
        self.path.write_text('private')
        watch.monitor(events, 260, '', notify)
        self.assertEqual(json.loads(output.call_args.args[0])['problems'], ['media-history-watch'])
        self.write(checkedAt=310)
        watch.monitor(events, 320, '', notify)
        self.assertEqual(json.loads(output.call_args.args[0])["problems"], [])
        notify.send.assert_called_once()
        self.assertIn('since 100 ', notify.send.call_args.args[1])
        self.assertNotIn('private', str(output.mock_calls + notify.mock_calls))
        self.assertEqual(events.db.execute('select link,onset,resolved,seq from incidents').fetchall(),
                         [('media-history-watch', 100, 320, 'seq')])
