#!/usr/bin/env -S nix shell nixpkgs#python3 --command python3 -I
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest


class Watch(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.private, self.live, self.output = [root / name for name in ('private', 'live', 'out')]
        for path in self.private, self.live, self.output:
            path.mkdir(mode=0o700)
        self.path = self.live / 'jellyfin.db'
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.executescript('''
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE BaseItems(Id TEXT PRIMARY KEY,Path,Type,ParentIndexNumber,IndexNumber);
            CREATE TABLE BaseItemProviders(ItemId,ProviderId,ProviderValue);
            CREATE TABLE UserData(ItemId,UserId,CustomDataKey,AudioStreamIndex,IsFavorite,
                LastPlayedDate,Likes,PlayCount,PlaybackPositionTicks,Played,Rating,
                SubtitleStreamIndex,RetentionDate,FutureField);
            INSERT INTO BaseItems VALUES ('a','/private','Movie',NULL,NULL), ('b','/live','Movie',NULL,NULL);
            INSERT INTO BaseItemProviders VALUES ('a','Tvdb','42');
            INSERT INTO UserData(ItemId,UserId,CustomDataKey,FutureField) VALUES
                ('a','viewer','','private'),('a','viewer','custom','other'),('b','viewer','','unprotected');
        ''')
        backup = root / 'before.db'
        target = sqlite3.connect(backup)
        self.db.backup(target)
        target.close()
        for path in self.live.iterdir():
            path.chmod(0o400)
        self.live.chmod(0o500)
        self.addCleanup(self.live.chmod, 0o700)
        self.scope = self.private / 'scope.json'
        self.scope.write_text(json.dumps([dict(item='a', path='/private', history=2)]))
        self.scope.chmod(0o600)
        self.init = ['--initialize', backup]
        self.call(0, *self.init)
        self.archive = self.private / 'baseline.json'
        self.original = self.archive.read_bytes()

    def call(self, code, *args):
        result = subprocess.run([sys.executable, Path(__file__).with_name('media-history-watch.py'),
                                 self.private, *args], capture_output=True, timeout=5)
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertFalse(result.stdout)
        for token in (b'private/', b'viewer', b'custom', b'42'):
            self.assertNotIn(token, result.stderr)

    def check(self, code):
        self.db.commit()
        before = {p: p.read_bytes() for p in self.live.iterdir()}
        self.call(code, '--check', self.path, self.output)
        self.assertEqual(before, {p: p.read_bytes() for p in self.live.iterdir()})
        status, = self.output.iterdir()
        self.assertEqual(status.stat().st_mode & 0o777, 0o600)
        self.assertLess(status.stat().st_size, 256)
        report = json.loads(status.read_bytes())
        self.assertEqual(report.pop('state'), ['ok', 'alert', 'unknown'][code])
        self.assertEqual(report.pop('version'), 1)
        self.assertIsInstance(report.pop('checkedAt'), int)
        if code == 2:
            self.assertEqual(report, {})
        return report

    def test_churn_and_loss(self):
        self.call(2, *self.init)
        self.assertNotIn(b'unprotected', self.original)
        self.assertEqual(self.archive.stat().st_mode & 0o777, 0o400)
        rows = json.loads(self.original)['payload']['items']['a']['rows']
        self.assertEqual([r['FutureField'] for r in rows], ['private', 'other'])
        for n in range(35):
            self.db.execute('UPDATE UserData SET PlaybackPositionTicks=?', (n,))
            self.assertEqual(self.check(0), dict(protectedKeys=2, missingKeys=0, identityDrift=0))
        self.db.execute("UPDATE UserData SET CustomDataKey='new' WHERE CustomDataKey='custom'")
        self.assertEqual(self.check(1)['missingKeys'], 1)
        self.assertEqual(self.archive.read_bytes(), self.original)

    def test_identity(self):
        self.db.execute("UPDATE BaseItemProviders SET ProviderValue='99'")
        self.assertEqual(self.check(1), dict(protectedKeys=2, missingKeys=0, identityDrift=1))

    def test_ambiguous(self):
        self.db.execute('INSERT INTO UserData SELECT * FROM UserData')
        self.check(2)

    def test_schema(self):
        self.check(0)
        self.db.execute('ALTER TABLE UserData DROP COLUMN FutureField')
        self.check(2)

    def test_corrupt(self):
        self.archive.chmod(0o600)
        self.archive.write_bytes(self.original.replace(b'viewer', b'hidden'))
        self.archive.chmod(0o400)
        self.check(2)

    def test_scope_disagreement(self):
        self.scope.write_text(self.scope.read_text().replace('"history": 2', '"history": 3'))
        self.check(2)
        self.assertEqual(self.archive.read_bytes(), self.original)

    def test_missing_sidecar(self):
        self.check(0)
        self.live.chmod(0o700)
        shm = self.live / 'jellyfin.db-shm'
        held = shm.rename(self.live / 'held')
        self.live.chmod(0o500)
        try:
            self.check(2)
        finally:
            self.live.chmod(0o700)
            held.rename(shm)

    def test_unsafe(self):
        self.live.chmod(0o700)
        self.check(2)
        self.live.chmod(0o500)
        self.private.chmod(0o755)
        self.check(2)


if __name__ == '__main__':
    unittest.main()
