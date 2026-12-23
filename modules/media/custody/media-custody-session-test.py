"""Disposable single-episode fixtures. No service discovery or credentials."""
import json
import runpy
import unittest
import uuid


class Session(unittest.TestCase):
    def test_new_session_cannot_ignore_lost_hold_projection_before_recovery(self):
        session, token = self.start()
        session.send(token)
        session.close()
        (self.root / "deletion-holds.json").unlink()
        self.event = str(uuid.uuid4()).upper()
        with self.assertRaises(ValueError):
            self.start()
        self.assertEqual(self.calls, [False])

    def test_lost_hold_projection_rebuilt_but_never_replayed(self):
        session, token = self.start()
        session.send(token)
        session.close()
        (self.root / 'deletion-holds.json').unlink()
        self.assertEqual(self.recover(200), {self.event: 'review'})
        self.assertEqual(self.holds()[0]['eventId'], self.event)
        self.assertEqual(self.calls, [False])

    def test_outstanding_work_prevents_restoration(self):
        session, token = self.start()
        session.send(token)
        self.fail_write = True
        with self.assertRaises(TimeoutError):
            session.send('failure')
        self.fail_write = None
        self.db.execute("INSERT INTO imports VALUES ('processing')")
        self.assertEqual(self.recover(200), {self.event: 'retry'})
        self.assertEqual(self.calls, [False, True])
        self.assertEqual(len(self.holds()), 1)

    def test_pack_job_arriving_after_preview_denies_ready(self):
        session, token = self.start()
        self.db.execute("INSERT INTO download_submissions VALUES ('t',NULL,'downloading')")
        with self.assertRaises(ValueError):
            session.send(token)
        self.assertEqual(self.calls, [])

    def test_queued_search_and_unknown_pending_state_fail_closed(self):
        for table, values in [('workflow_operations', "NULL,'running'"),
                              ('pending_releases', "'t',NULL"), ('imports', "'processing'")]:
            with self.subTest(table=table):
                self.db.execute(f'INSERT INTO {table} VALUES ({values})')
                with self.assertRaises(ValueError):
                    self.start()
                self.db.execute(f'DELETE FROM {table}')

    def test_job_arriving_during_suspension_keeps_hold_after_restart(self):
        session, token = self.start()
        self.db.execute('''CREATE TRIGGER competing AFTER UPDATE ON episodes BEGIN
            INSERT INTO pending_releases VALUES ('t','waiting'); END''')
        with self.assertRaises(ValueError):
            session.send(token)
        self.assertEqual(self.recover(1500), {self.event: 'review'})
        self.assertEqual(self.calls, [False])
        self.assertEqual(len(self.holds()), 1)

    def test_retry_exhaustion_is_durable(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.fail_write = True
        with self.assertRaises(TimeoutError):
            session.send('failure')
        for now in (1, 31, 151, 451, 1351):
            self.recover(now)
        self.fail_write = None
        self.assertEqual(self.recover(7200), {self.event: 'review'})
        self.assertEqual(json.loads((self.root / 'custody-alerts.json').read_text()),
                         {self.event: 'review'})
        self.assertEqual(self.calls, [False] + [True] * 6)
        self.assertEqual(len(self.holds()), 1)

    def test_previously_unmonitored_episode_is_not_enabled(self):
        self.db.execute("UPDATE episodes SET monitored=0 WHERE id='e'")
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.assertEqual(session.send('failure'), 'ok')
        self.assertEqual(self.calls, [])

    def test_explicit_request_cancels_old_restoration(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.module['deletion'](self.root, self.db, self, 'request', self.holds()[0])
        with self.assertRaises(ValueError):
            session.send('failure')
        self.assertEqual(self.calls, [False])

    def test_filter_socket_round_trip(self):
        import socket
        import subprocess
        import sys
        if len(sys.argv) < 3:
            self.skipTest('requires compiled Jellyfin fixture')
        path = str(self.root / 'fixture.sock')
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(path)
            listener.listen(1)
            listener.settimeout(4)
            with subprocess.Popen([*sys.argv[1:3], path, self.actor, self.item, self.event, str(self.media)]) as child:
                client, _ = listener.accept()
                with client:
                    self.module['serve_episode'](client, self.root, self.db, self.db, self)
                self.assertEqual(child.wait(timeout=4), 0)
        self.assertEqual(self.calls, [False, True])
        self.assertEqual(self.holds(), [])

    def recover(self, now):
        recovered = runpy.run_path('media-custody.py')
        return recovered['recover_sessions'](self.root, self.db, self.db, self, now)

    def test_restore_retry_survives_restart_and_respects_backoff(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.fail_write = True
        with self.assertRaises(TimeoutError):
            session.send('failure')
        self.assertEqual(len(self.holds()), 1)
        self.assertEqual(self.recover(100)[self.event], 'retry')
        self.fail_write = None
        self.assertEqual(self.recover(101)[self.event], 'retry')
        self.assertEqual(self.calls, [False, True, True])
        self.assertEqual(self.recover(131), {})
        self.assertEqual(self.holds(), [])
        self.assertEqual(self.recover(200), {})
        self.assertEqual(self.calls, [False, True, True, True])

    def test_crash_after_ready_does_not_infer_deletion_or_restore(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        session.close()
        self.assertEqual(self.recover(100)[self.event], 'review')
        self.assertEqual(self.calls, [False])
        self.assertEqual(len(self.holds()), 1)

    def test_suspension_timeout_no_permission_or_delete_replay(self):
        session, token = self.start()
        self.fail_write = False
        with self.assertRaises(TimeoutError):
            session.send(token)
        self.assertEqual(self.recover(100)[self.event], 'review')
        self.assertEqual(self.calls, [False])
        self.assertEqual(len(self.holds()), 1)

    fixture = runpy.run_path('media-custody-test.py')['Custody']

    def setUp(self):
        self.fixture.setUp(self)
        self.media, self.item, self.event = self.fixture.episode_fixture(self)
        self.session = self.module['episode_session']
        self.actor = str(uuid.uuid4())
        self.calls = []
        self.fail_write = None

    def mutate(self, field, input_type, value, selection):
        self.assertEqual((field, input_type, selection),
                         ('setEpisodeMonitored', 'SetEpisodeMonitoredInput', 'id monitored'))
        self.assertEqual(value['episodeId'], 'e')
        desired = value['monitored']
        self.calls.append(desired)
        if self.fail_write is desired:
            raise TimeoutError()
        self.db.execute('UPDATE episodes SET monitored=? WHERE id=?', (desired, 'e'))
        return {'id': 'e', 'monitored': desired}

    def start(self):
        session = self.session(self.root, self.db, self.db, self, self.actor, self.item, self.event)
        self.addCleanup(session.close)
        preview = next(session)
        self.assertEqual(preview['path'], str(self.media))
        self.assertEqual(preview['episodeId'], 'e')
        self.assertEqual(preview['files'], 1)
        self.assertFalse(self.calls)
        return session, preview['token']

    def holds(self):
        return json.loads((self.root / 'deletion-holds.json').read_text())

    def test_suspended_before_unlink_and_stays_off_after_confirmation(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.assertEqual(self.calls, [False])
        self.assertEqual(self.holds()[0]['episodeId'], 'e')
        self.media.unlink()
        self.db.execute('DELETE FROM BaseItems')
        self.assertEqual(session.send('success'), 'ok')
        self.assertEqual(self.calls, [False])
        self.assertEqual(len(self.holds()), 1)

    def test_move_is_never_a_confirmed_unlink(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.media.rename(self.media.with_name('moved.mkv'))
        self.db.execute('DELETE FROM BaseItems')
        with self.assertRaises(ValueError):
            session.send('success')
        self.assertEqual(self.calls, [False])
        self.assertEqual(len(self.holds()), 1)

    def test_stale_preview_denied(self):
        session, token = self.start()
        with self.assertRaises(ValueError):
            session.send(token + 'x')
        self.assertFalse(self.calls)

    def test_refusal_restores_only_original_monitor(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.assertEqual(session.send('failure'), 'ok')
        self.assertEqual(self.calls, [False, True])
        self.assertEqual(self.holds(), [])

    def test_no_widening_on_failure(self):
        session, token = self.start()
        self.assertEqual(session.send(token), 'ready')
        self.db.execute('UPDATE collections SET monitored=0')
        with self.assertRaises(ValueError):
            session.send('failure')
        self.assertEqual(self.calls, [False])
        self.assertEqual(len(self.holds()), 1)


if __name__ == '__main__':
    unittest.main(argv=[__file__])
