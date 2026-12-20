import json
import runpy
import sqlite3
import tempfile
import unittest
from pathlib import Path


class Custody(unittest.TestCase):
    def test_episode_role_review_does_not_confuse_secondary_and_absent_links(self):
        self.db.executescript('''
          CREATE TABLE media_files(id,title_id,file_path,role);
          CREATE TABLE file_episode_map(file_id,episode_id,role);
          INSERT INTO episodes VALUES('last','t',1,'1','3','44',NULL);
          INSERT INTO media_files VALUES ('a','t','first','primary'),
            ('b','t','second','primary'), ('c','t','third','primary');
          INSERT INTO file_episode_map VALUES ('a','e','primary'), ('a','other','primary'),
            ('a','last','primary'), ('b','other','additional');
        ''')
        review = self.module['episode_role_review']
        self.db.execute('PRAGMA query_only=ON')
        issues = review(self.db)
        self.assertEqual({r['file']: r['issue'] for r in issues},
                         {'a': 'multiple-primary', 'b': 'additional-only', 'c': 'unlinked'})
        second, = [r for r in issues if r['file'] == 'b']
        self.assertEqual(second['links'], [dict(episode='other', role='additional', season='1',
                                                number='2', primary='a')])
        self.db.execute('PRAGMA query_only=OFF')
        self.db.execute("DELETE FROM file_episode_map WHERE file_id='a' AND episode_id!='e'")
        self.db.execute("UPDATE file_episode_map SET role='primary' WHERE file_id='b'")
        self.db.execute("INSERT INTO file_episode_map VALUES('c','last','primary')")
        self.assertEqual(review(self.db), [])

    def episode_fixture(self):
        import uuid
        item, event = (str(uuid.uuid4()).upper() for _ in range(2))
        media = self.root / 'tv/simon/Show/S01E01.mkv'
        media.parent.mkdir(parents=True)
        media.write_bytes(b'video')
        self.db.executescript('''
          ALTER TABLE titles ADD COLUMN folder_path;
          CREATE TABLE library_roots(library_id,path);
          CREATE TABLE media_files(id,title_id,file_path,size_bytes,role);
          CREATE TABLE file_episode_map(file_id,episode_id,role);
          INSERT INTO file_episode_map VALUES('f','e','primary');
          CREATE TABLE BaseItems(Id,Path,Type,ParentIndexNumber,IndexNumber);
          CREATE TABLE BaseItemProviders(ItemId,ProviderId,ProviderValue);
          CREATE TABLE UserData(ItemId,UserId,PlayCount);
        ''')
        self.db.execute('UPDATE titles SET folder_path=?', (str(media.parent),))
        self.db.execute('INSERT INTO library_roots VALUES(?,?)', ('l',str(media.parent.parent)))
        self.db.execute('INSERT INTO media_files VALUES(?,?,?,?,\'primary\')', ('f','t',str(media),5))
        self.db.execute('INSERT INTO BaseItems VALUES(?,?,?,1,1)', (item,str(media),'MediaBrowser.Controller.Entities.TV.Episode'))
        self.db.execute('INSERT INTO UserData VALUES(?,?,?)', (item,'user',4))
        self.db.execute("INSERT INTO BaseItemProviders VALUES(?,'Tvdb','42')", (item,))
        self.db.executescript("""
            CREATE TABLE collections(id,title_id,monitored);
            CREATE TABLE download_submissions(title_id,episode_id,tracked_state);
            CREATE TABLE pending_releases(title_id,status);
            CREATE TABLE imports(status);
            CREATE TABLE workflow_operations(title_id,status);
            INSERT INTO collections VALUES('season','t',1);
            ALTER TABLE episodes ADD COLUMN collection_id;
            UPDATE episodes SET collection_id='season';
        """)
        return media, item, event

    def test_verified_jellyfin_intent_and_result(self):
        import uuid
        media, item, event = self.episode_fixture()
        pinned = media.open('rb')
        self.addCleanup(pinned.close)
        def send(action, fd=pinned.fileno()):
            self.module['jellyfin_event'](self.root, self.db, self.db, self, action, item, event, original_fd=fd)
        for sql in [
            "UPDATE media_files SET role='additional'",
            "UPDATE file_episode_map SET role='additional'",
            "UPDATE BaseItems SET IndexNumber=2",
            "UPDATE BaseItems SET ParentIndexNumber=2",
            "UPDATE BaseItemProviders SET ProviderValue='999'",
            "INSERT INTO file_episode_map VALUES('other-file','e','additional')",
            "INSERT INTO file_episode_map VALUES('f','other','primary')",
            "INSERT INTO BaseItems SELECT 'other',Path,Type,1,1 FROM BaseItems",
            "UPDATE titles SET library_id='other'",
            "UPDATE episodes SET title_id='other'",
        ]:
            self.db.execute('SAVEPOINT refusal')
            self.db.execute(sql)
            with self.subTest(sql=sql), self.assertRaises(ValueError):
                send('begin')
            self.db.execute('ROLLBACK TO refusal')
            self.db.execute('RELEASE refusal')
            event = str(uuid.uuid4()).upper()
        send('begin')
        holds = self.root / 'deletion-holds.json'
        self.assertEqual(json.loads(holds.read_text())[0]['episodeId'], 'e')
        with self.assertRaises(ValueError):
            send('success')
        send('failure')
        self.assertEqual(json.loads(holds.read_text()), [])
        event = str(uuid.uuid4()).upper()
        send('begin')
        media.unlink()
        self.db.execute('DELETE FROM BaseItems')
        with self.assertRaises(ValueError):
            send('success', None)
        with tempfile.TemporaryFile() as unrelated, self.assertRaises(ValueError):
            send('success', unrelated.fileno())
        for sql in ["UPDATE titles SET library_id='other'", "UPDATE media_files SET id='new'",
                    "UPDATE file_episode_map SET role='additional'", "UPDATE episodes SET season_number=2"]:
            self.db.execute('SAVEPOINT changed')
            self.db.execute(sql)
            with self.subTest(sql=sql), self.assertRaises(ValueError):
                send('success')
            self.db.execute('ROLLBACK TO changed')
            self.db.execute('RELEASE changed')
            self.assertEqual(self.db.execute('select sum(monitored) from episodes').fetchone(), (2,))
            self.assertEqual(len(json.loads(holds.read_text())), 1)
        send('success')
        send('success')
        self.assertEqual(self.db.execute('select sum(monitored) from episodes').fetchone(), (1,))
        self.assertEqual(len(json.loads(holds.read_text())), 1)

    def test_watch_history_survives_jellyfin_foreign_key_cascade(self):
        self.db.executescript('''
          PRAGMA foreign_keys=ON;
          CREATE TABLE BaseItems(Id TEXT PRIMARY KEY,Path TEXT,Type TEXT);
          CREATE TABLE UserData(ItemId TEXT REFERENCES BaseItems(Id) ON DELETE CASCADE,
            UserId TEXT,CustomDataKey TEXT,Played INTEGER,PlayCount INTEGER,
            PlaybackPositionTicks INTEGER,IsFavorite INTEGER,LastPlayedDate TEXT,
            PRIMARY KEY(ItemId,UserId,CustomDataKey));
          INSERT INTO BaseItems VALUES('old','/tv/show.mkv','TV.Episode');
          INSERT INTO UserData VALUES('old','one','provider',1,4,0,1,'2026-10-01'),
             ('old','one','legacy',0,0,300,0,NULL),('old','two','provider',0,0,900,0,NULL);
        ''')
        expected = self.db.execute('SELECT * FROM UserData').fetchall()
        snapshot = self.module['history_snapshot'](self.db, 'old')
        self.module['publish'](self.root / 'history.json', snapshot)
        self.db.execute("DELETE FROM BaseItems WHERE Id='old'")
        self.assertEqual(self.db.execute('SELECT count(*) FROM UserData').fetchone(), (0,))
        saved = json.loads((self.root / 'history.json').read_text())
        self.assertEqual(sorted(tuple(row.values()) for row in saved), sorted(expected))

    def test_staging_never_infers_ownership_from_release_name(self):
        self.db.executescript('''
          CREATE TABLE download_cleanup(download_id, outcome, payload_checkpoint, source_title);
          INSERT INTO download_cleanup VALUES('d', 'payload_and_entry_removed', '{}', 'show');
        ''')
        job = self.root / 'nzbfast/Series/show'
        job.mkdir(parents=True)
        donor = job / 'work.rar.nzbfast-partial'
        donor.write_bytes(b'only copy')
        rows = self.module['staging'](self.db, self.root)
        self.assertEqual(rows[str(job)]['receipt'], [])
        self.assertEqual(rows[str(job)]['nameOnly'], ['d'])
        self.assertEqual(donor.read_bytes(), b'only copy')

    def test_match_stale_paths_without_crossing_owners(self):
        media = self.root / 'media'
        relative = 'Show/S01E01.mkv'
        stale = media / 'tv' / relative
        live = media / 'tv/simon' / relative
        live.parent.mkdir(parents=True)
        live.write_bytes(b'file')
        self.db.executescript('''
          ALTER TABLE titles ADD COLUMN folder_path;
          ALTER TABLE titles ADD COLUMN name;
          CREATE TABLE media_files(id,title_id,file_path,size_bytes,role);
          CREATE TABLE file_episode_map(file_id,episode_id,role);
          INSERT INTO file_episode_map VALUES('f','e','primary');
          CREATE TABLE library_roots(library_id,path);
          CREATE TABLE BaseItems(Id,Path,ParentIndexNumber,IndexNumber,Type);
          CREATE TABLE UserData(ItemId,UserId,PlayCount);
          INSERT INTO UserData VALUES('old','watcher',3);
        ''')
        self.db.execute('UPDATE titles SET folder_path=?', (str(live.parent),))
        self.db.execute('INSERT INTO library_roots VALUES(?,?)', ('l', str(live.parent.parent)))
        self.db.execute('INSERT INTO media_files VALUES(?,?,?,?,\'primary\')', ('f','t',str(live),4))
        for key,path in [('old',stale),('live',live)]:
            self.db.execute('INSERT INTO BaseItems VALUES(?,?,1,1,"TV.Episode")', (key,str(path)))
        audit = self.module['audit']
        result = audit(self.db, self.db, media)
        self.assertEqual(result['stale'][0]['candidate'], 'live')
        self.assertEqual(result['stale'][0]['history'], 1)
        for table in ('media_files', 'file_episode_map'):
            self.db.execute(f"UPDATE {table} SET role='additional'")
            with self.subTest(table=table):
                review = audit(self.db, self.db, media)
                self.assertFalse(review['episodes']['e']['files'])
                self.assertIsNone(review['stale'][0]['candidate'])
            self.db.execute(f"UPDATE {table} SET role='primary'")
        self.db.execute("UPDATE titles SET library_id='family'")
        self.assertIsNone(audit(self.db, self.db, media)['stale'][0]['candidate'])
        self.assertEqual(self.db.execute('SELECT PlayCount FROM UserData').fetchone(), (3,))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript('''
            CREATE TABLE titles(id,library_id,facet,monitored,deleted_at);
            INSERT INTO titles VALUES('t','l','series',1,NULL);
            CREATE TABLE episodes(id,title_id,monitored,season_number,episode_number,tvdb_id,tmdb_id);
            INSERT INTO episodes VALUES('e','t',1,'1','1','42',NULL),('other','t',1,'1','2','43',NULL);
        ''')
        self.scope = dict(titleId='t', libraryId='l', episodeId='e', eventId='receipt')
        self.module = runpy.run_path('media-custody.py')

    def test_exact_deletion(self):
        def submit(action, **changes):
            self.module['deletion'](self.root, self.db, self, action, self.scope | changes)
            return json.loads((self.root / 'deletion-holds.json').read_text())

        with self.assertRaises(ValueError):
            submit('intent', libraryId='family')
        self.assertEqual(submit('intent'), [self.scope])
        self.assertEqual(submit('intent'), [self.scope])
        with self.assertRaises(ValueError):
            submit('success', episodeId='other')
        self.assertEqual(self.db.execute('select sum(monitored) from episodes').fetchone(), (2,))
        self.assertEqual(submit('success'), [self.scope])
        self.assertEqual(submit('success'), [self.scope])
        self.assertEqual(self.db.execute('select sum(monitored) from episodes').fetchone(), (1,))
        self.assertEqual(submit('request'), [])
        self.assertEqual(submit('intent'), [])
        submit('intent', eventId='next')
        self.assertEqual(submit('failure', eventId='next'), [])

    def mutate(self, field, input_type, value, selection):
        self.assertEqual(field, 'setEpisodeMonitored')
        self.assertEqual(value, {'episodeId': 'e', 'monitored': False})
        self.db.execute("UPDATE episodes SET monitored=0 WHERE id='e'")
        return {'id': 'e', 'monitored': False}


if __name__ == '__main__':
    unittest.main()
