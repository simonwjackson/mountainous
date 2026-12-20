"""Exercise the offline guard with disposable catalog and archive files."""
import json
from pathlib import Path
import runpy
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


class Guard(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.source = Path(tmp.name) / 'fixture.db'
        self.state = Path(tmp.name) / 'state'
        self.state.mkdir(mode=0o700)
        self.archive = self.state / 'history.json'
        self.db = sqlite3.connect(self.source)
        self.addCleanup(self.db.close)
        self.db.executescript('''
            CREATE TABLE BaseItems(Id TEXT PRIMARY KEY,Path,Type,ParentIndexNumber,IndexNumber);
            CREATE TABLE BaseItemProviders(ItemId,ProviderId,ProviderValue);
            CREATE TABLE UserData(ItemId,UserId,CustomDataKey,AudioStreamIndex,IsFavorite,
                LastPlayedDate,Likes,PlayCount,PlaybackPositionTicks,Played,Rating,
                SubtitleStreamIndex,RetentionDate,FutureField);
            INSERT INTO BaseItems VALUES('movie','/secret','Movie',NULL,NULL);
            INSERT INTO UserData(ItemId,UserId,CustomDataKey,FutureField) VALUES
                ('movie','viewer','first','secret'),('movie','viewer','second','other');
        ''')
        self.call(0, '--initialize')
        self.original = self.archive.read_bytes()

    def call(self, code, *options):
        self.db.commit()
        before = self.source.read_bytes()
        result = subprocess.run([sys.executable, 'media-custody-guard.py', self.source, self.state, *options],
                                text=True, capture_output=True, timeout=4)
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertEqual(self.source.read_bytes(), before)
        for value in ('secret', 'viewer', 'movie'):
            self.assertNotIn(value, result.stdout + result.stderr)
        if code == 2:
            self.assertFalse(result.stdout)
            self.assertTrue(result.stderr)
        else:
            return json.loads(result.stdout)

    def test_loss_of_one_key_stays_visible_after_later_changes(self):
        self.assertEqual(self.archive.stat().st_mode & 0o777, 0o600)
        self.call(0)
        self.assertEqual(self.archive.read_bytes(), self.original)
        self.db.execute("DELETE FROM UserData WHERE CustomDataKey='second'")
        alert = self.call(1)['incidents']
        self.assertEqual(alert, [dict(before=1, after=2, missingRows=1, identityDrift=0)])
        self.db.execute('UPDATE UserData SET FutureField=NULL')
        self.assertEqual(self.call(1)['incidents'], alert)
        self.assertEqual(self.call(1)['version'], 3)
        first, second, third = json.loads(self.archive.read_bytes())['versions']
        self.assertEqual(first['snapshot']['items']['movie']['rows'][0]['FutureField'], 'secret')
        self.assertEqual(second['delta']['missing'], {'movie': [['viewer', 'second']]})
        self.assertEqual(third['delta']['changed'], 1)

    def test_changed_identity_cannot_cover_old_item(self):
        self.db.execute("UPDATE BaseItems SET Path='/other'")
        self.assertEqual(self.call(1)['incidents'][0]['identityDrift'], 1)

    def test_incomplete_or_ambiguous_read_never_advances(self):
        self.call(2, '--initialize')
        wal = Path(str(self.source) + '-wal')
        wal.touch()
        self.call(2)
        wal.unlink()
        self.db.execute('INSERT INTO UserData SELECT * FROM UserData LIMIT 1')
        self.call(2)
        self.db.execute('DELETE FROM UserData WHERE rowid=3')
        self.db.execute('DELETE FROM BaseItems')
        self.call(2)
        self.db.execute('DROP TABLE UserData')
        self.call(2)
        self.assertEqual(self.archive.read_bytes(), self.original)

    def test_invalid_archive_permissions_corruption_and_missing_baseline(self):
        self.state.chmod(0o755)
        self.call(2)
        self.state.chmod(0o700)
        self.archive.chmod(0o644)
        self.call(2)
        self.archive.chmod(0o600)
        self.archive.write_bytes(self.original.replace(b'secret', b'edited'))
        self.call(2)
        self.archive.unlink()
        self.call(2)
        self.assertFalse(self.archive.exists())

    def test_limits_and_short_reads_preserve_existing_versions(self):
        guard = runpy.run_path('media-custody-guard.py')
        self.db.execute('DELETE FROM UserData WHERE rowid=1')
        self.db.commit()
        with patch.dict(guard['capture'].__globals__['reconcile'], history=lambda *_: {}):
            with self.assertRaises(ValueError):
                guard['capture'](self.source)
        for limit in ('LIMIT', 'VERSIONS'):
            with patch.dict(guard['publish'].__globals__, {limit: 1}):
                with self.assertRaises(OverflowError):
                    guard['publish'](None, self.archive, [{}, {}])
        self.assertEqual(self.archive.read_bytes(), self.original)


if __name__ == '__main__':
    unittest.main()
