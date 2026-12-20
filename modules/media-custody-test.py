import json
import runpy
import sqlite3
import tempfile
import unittest
from pathlib import Path


class Custody(unittest.TestCase):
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
          CREATE TABLE media_files(id,title_id,file_path,size_bytes);
          CREATE TABLE file_episode_map(file_id,episode_id);
          INSERT INTO file_episode_map VALUES('f','e');
          CREATE TABLE library_roots(library_id,path);
          CREATE TABLE BaseItems(Id,Path,ParentIndexNumber,IndexNumber,Type);
          CREATE TABLE UserData(ItemId,UserId,PlayCount);
          INSERT INTO UserData VALUES('old','watcher',3);
        ''')
        self.db.execute('UPDATE titles SET folder_path=?', (str(live.parent),))
        self.db.execute('INSERT INTO library_roots VALUES(?,?)', ('l', str(live.parent.parent)))
        self.db.execute('INSERT INTO media_files VALUES(?,?,?,?)', ('f','t',str(live),4))
        for key,path in [('old',stale),('live',live)]:
            self.db.execute('INSERT INTO BaseItems VALUES(?,?,1,1,"TV.Episode")', (key,str(path)))
        audit = self.module['audit']
        result = audit(self.db, self.db, media)
        self.assertEqual(result['stale'][0]['candidate'], 'live')
        self.assertEqual(result['stale'][0]['history'], 1)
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
            CREATE TABLE episodes(id,title_id,monitored);
            INSERT INTO episodes VALUES('e','t',1),('other','t',1);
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
