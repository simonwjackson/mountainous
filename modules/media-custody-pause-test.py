#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Disposable SQLite and fake GraphQL only. No controller, network or removal."""
import json
import runpy
import unittest


class Pause(unittest.TestCase):
    fixture = runpy.run_path('media-custody-test.py')['Custody']

    def setUp(self):
        self.fixture.setUp(self)
        self.media, item, self.event = self.fixture.episode_fixture(self)
        self.db.executescript('''
            ALTER TABLE pending_releases ADD COLUMN wanted_item_id;
            CREATE TABLE libraries(id,facet);
            INSERT INTO libraries VALUES ('l','series');
            CREATE TABLE wanted_items(id,title_id,episode_id,media_type,collection_id,
                series_movie_link_id,status,created_at,updated_at,last_search_at,grabbed_release);
            INSERT INTO wanted_items VALUES
                ('w2','t','e','episode',NULL,NULL,'completed','a','b',NULL,NULL),
                ('w1','t','other','episode','season',NULL,'wanted','a','b',NULL,NULL);
        ''')
        self.module['jellyfin_event'](self.root, self.db, self.db, None, 'begin', item, self.event)
        self.args = self.root, self.db, self.db
        self.adapter = runpy.run_path('media-custody-pause.py')
        self.preview = self.adapter['inspect_claim'](*self.args, self.event)
        self.calls = []
        self.reply = {'data': {'pauseWantedItem': {'id': 'w2'}}}

    def entry(self):
        return json.loads((self.root / 'episode-pauses.json').read_text())[self.event]

    def post(self, text):
        self.assertEqual(text, 'mutation{pauseWantedItem(id:"w2"){id}}')
        self.calls.append(text)
        self.assertEqual(self.entry()['phase'], 'uncertain')
        self.db.executescript("UPDATE wanted_items SET status='paused',updated_at='c' WHERE id='w2';")
        return self.reply

    def pause(self, post=None):
        self.adapter['pause'](*self.args, post or self.post, self.preview)

    def restart(self):
        self.adapter = runpy.run_path('media-custody-pause.py')
        return self.adapter['review'](*self.args)

    def test_exact_only_no_resume_even_on_failure(self):
        self.pause()
        self.assertEqual(self.entry()['phase'], 'paused')
        self.assertEqual(self.restart(), {})
        self.module['deletion'](self.root, self.db, None, 'failure', self.preview['scope'])
        self.assertIn(self.event, self.restart())
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(dict(self.db.execute('SELECT id,status FROM wanted_items')),
                         {'w2': 'paused', 'w1': 'wanted'})
        self.assertEqual(list(self.db.execute('SELECT monitored FROM episodes')), [(1,), (1,)])
        self.assertEqual(self.media.read_bytes(), b'video')

    def test_invalid_native_and_stale_preview(self):
        for change in ["episode_id='absent'", "title_id='family'", "media_type='movie'",
                       "collection_id='other'", "series_movie_link_id='link'", "id='changed'",
                       "updated_at='new'", "grabbed_release='pack'", "status='paused'",
                       "status='grabbed'", "status='wanted'", "status=NULL"]:
            with self.subTest(change=change):
                self.db.executescript(f"UPDATE wanted_items SET {change} WHERE id='w2';")
                with self.assertRaises(ValueError):
                    self.pause()
                self.db.executescript("""UPDATE wanted_items SET id='w2',episode_id='e',title_id='t',
                    media_type='episode',collection_id=NULL,series_movie_link_id=NULL,updated_at='b',
                    grabbed_release=NULL,status='completed' WHERE id!='w1';""")
        self.assertFalse(self.calls)

    def test_wrong_library(self):
        self.db.executescript("UPDATE libraries SET facet='movie';")
        with self.assertRaises(ValueError):
            self.pause()
        self.assertFalse(self.calls)

    def test_competing_native_claim(self):
        self.db.executescript("UPDATE wanted_items SET episode_id='e', title_id='family' WHERE id='w1';")
        with self.assertRaises(ValueError):
            self.pause()
        self.assertFalse(self.calls)

    def test_conflicting_title_hold(self):
        scope = dict(self.preview['scope'], eventId='another', episodeId=None)
        self.module['deletion'](self.root, self.db, None, 'intent', scope)
        with self.assertRaises(ValueError):
            self.pause()
        self.assertFalse(self.calls)

    def test_standby_pack_anchored_on_sibling_fd1ed3d6(self):
        self.db.executescript("INSERT INTO pending_releases VALUES ('t','standby','w1');")
        with self.assertRaises(ValueError):
            self.pause()
        self.assertFalse(self.calls)

    def test_active_sibling(self):
        self.db.executescript("INSERT INTO download_submissions VALUES ('t','other','downloading');")
        with self.assertRaises(ValueError):
            self.pause()
        self.assertFalse(self.calls)

    def test_late_sibling_standby_alert_survives_restart(self):
        self.pause()
        self.db.executescript("INSERT INTO pending_releases VALUES ('t','standby','w1');")
        self.assertIn(self.event, self.restart())
        self.db.executescript("UPDATE pending_releases SET status='expired';")
        self.assertIn(self.event, self.restart())
        self.assertEqual(len(self.calls), 1)

    def test_pending_during_pause(self):
        def race(text):
            result = self.post(text)
            self.db.executescript("INSERT INTO pending_releases VALUES ('t','waiting','w1');")
            return result
        with self.assertRaises(ValueError):
            self.pause(race)
        self.assertIn(self.event, self.restart())

    def test_ack_without_commit(self):
        with self.assertRaises(ValueError):
            self.pause(lambda text: self.reply)
        self.assertIn(self.event, self.restart())
        with self.assertRaises(ValueError):
            self.pause()
        self.assertFalse(self.calls)

    def test_uncommitted_pause(self):
        def pending(text):
            self.db.execute("UPDATE wanted_items SET status='paused' WHERE id='w2'")
            return self.reply
        with self.assertRaises(ValueError):
            self.pause(pending)
        self.db.rollback()
        self.assertIn(self.event, self.restart())

    def test_wrong_response_identity(self):
        self.reply['data']['pauseWantedItem']['id'] = 'w1'
        with self.assertRaises(ValueError):
            self.pause()
        self.assertIn(self.event, self.restart())

    def test_partial_response_despite_commit(self):
        self.reply['errors'] = [{'message': 'failed'}]
        with self.assertRaises(ValueError):
            self.pause()
        self.assertIn(self.event, self.restart())

    def test_lost_response_after_commit(self):
        def crash(text):
            self.post(text)
            raise SystemExit()
        with self.assertRaises(SystemExit):
            self.pause(crash)
        self.assertIn(self.event, self.restart())
        self.assertEqual(self.entry()['phase'], 'uncertain')
        self.assertEqual(len(self.calls), 1)


if __name__ == '__main__':
    unittest.main()
