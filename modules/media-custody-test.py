import json
import runpy
import sqlite3
import tempfile
import unittest
from pathlib import Path


class Custody(unittest.TestCase):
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
