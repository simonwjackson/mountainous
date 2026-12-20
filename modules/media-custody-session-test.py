"""Disposable single-episode fixtures. No service discovery or credentials."""
import json
import runpy
import unittest
import uuid


class Session(unittest.TestCase):
    fixture = runpy.run_path('media-custody-test.py')['Custody']

    def setUp(self):
        self.fixture.setUp(self)
        self.media, self.item, self.event = self.fixture.episode_fixture(self)
        self.session = self.module['episode_session']
        self.actor = str(uuid.uuid4())
        self.calls = []
        self.fail = None

    def mutate(self, field, input_type, value, selection):
        self.assertEqual((field, input_type, selection),
                         ('setEpisodeMonitored', 'SetEpisodeMonitoredInput', 'id monitored'))
        self.assertEqual(value['episodeId'], 'e')
        desired = value['monitored']
        self.calls.append(desired)
        if self.fail is desired:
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
    unittest.main()
