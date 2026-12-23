#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Check one synthetic episode import, never repair or recycle it.

Real: SQLite close/reopen, local bytes, media_pipeline.primary_files SQL.
Model: receipt schema, writer boundaries and review rule. Not Scryer's writer,
process death, power loss, or a test of native cleanup. The entire database
and destination directory belong to this one job, not a shared library.
"""
import importlib.util
import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

# The disposable probe receives a flat copy of the same production modules.
source = Path(__file__).resolve().parent
MODULES = source.parents[1] / 'pipeline' if source.name == '_tests' else source.parent / 'modules'
sys.path[:0] = [str(MODULES), str(MODULES.parent / 'reliability/media-reliability')]
# Match the installed module name without copying the hyphenated source.
spec = importlib.util.spec_from_file_location('media_acquisition', MODULES / 'media-acquisition.py')
sys.modules[spec.name] = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sys.modules[spec.name])
import media_pipeline


PAYLOAD = b'Unzen synthetic episode'
SCHEMA = '''
    CREATE TABLE titles(id PRIMARY KEY, library_id, facet, deleted_at);
    CREATE TABLE episodes(id PRIMARY KEY, title_id);
    CREATE TABLE media_files(id PRIMARY KEY, title_id, file_path, role, scan_status, created_at);
    CREATE TABLE file_episode_map(file_id, episode_id, role);
    CREATE TABLE imports(canonical_download_id, source_path, dest_path, status);
    INSERT INTO titles VALUES('show','family','series',NULL);
    INSERT INTO episodes VALUES('ep','show');
'''


def inspect(db, donor, dest):
    def query(name, sql):
        if name != 'scryer':
            raise AssertionError(name)
        return db.execute(sql).fetchall()

    with patch.object(media_pipeline, 'query', query):
        primary = [row[:4] for row in media_pipeline.primary_files()]
    # The production query filters out suspect rows. Don't let a second,
    # filtered-out mapping or receipt make an ambiguous job look unique.
    receipts = db.execute('SELECT * FROM imports').fetchall()
    mappings = db.execute('SELECT file_id, episode_id FROM file_episode_map').fetchall()
    files = db.execute('SELECT id FROM media_files').fetchall()
    if (receipts == [('job', str(donor), str(dest), 'completed')]
            and primary == [('family', 'show', 'ep', str(dest))]
            and mappings == [('file', 'ep')] and files == [('file',)]
            and list(dest.parent.iterdir()) == [dest] and not dest.is_symlink()
            and dest.is_file() and dest.read_bytes() == PAYLOAD):
        return 'complete'
    return 'keep donor for review'


class Restart(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        self.donor = root / 'donor.mkv'
        self.donor.write_bytes(PAYLOAD)
        self.dest = root / 'library' / 'episode.mkv'
        self.dest.parent.mkdir()
        self.seed(root / "fixture.db")

    def seed(self, path):
        self.path = path
        with closing(sqlite3.connect(self.path)) as db:
            db.executescript(SCHEMA)
            db.execute("INSERT INTO imports VALUES('job', ?, ?, 'processing')",
                       (str(self.donor), str(self.dest)))
            db.commit()

    def restart(self, expected='keep donor for review'):
        with closing(sqlite3.connect(self.path.as_uri() + '?mode=ro', uri=True)) as db:
            self.assertEqual(inspect(db, self.donor, self.dest), expected)
        self.assertEqual(self.donor.read_bytes(), PAYLOAD)

    def publish(self, commit=True, change=None):
        # closing, not the connection context manager: exiting with an open
        # transaction must discard it, not implicitly commit it.
        with closing(sqlite3.connect(self.path)) as db:
            db.execute('BEGIN')
            db.execute("INSERT INTO media_files VALUES('file','show',?,'primary','ok',CURRENT_TIMESTAMP)",
                       (str(self.dest),))
            db.execute("INSERT INTO file_episode_map VALUES('file','ep','primary')")
            db.execute("UPDATE imports SET status='completed'")
            if change:
                db.execute(change)
            if commit:
                db.commit()
            else:
                self.assertTrue(db.in_transaction)

    def test_restart_at_each_boundary(self):
        self.restart()
        partial = self.dest.with_suffix('.tmp_import')
        partial.write_bytes(PAYLOAD[:5])
        self.restart()
        partial.write_bytes(self.donor.read_bytes())
        self.restart()
        partial.rename(self.dest)
        self.restart()
        self.publish(commit=False)
        self.restart()
        with closing(sqlite3.connect(self.path.as_uri() + '?mode=ro', uri=True)) as db:
            self.assertEqual(db.execute('SELECT status FROM imports').fetchall(), [('processing',)])
            for table in ('media_files', 'file_episode_map'):
                self.assertEqual(db.execute(f'SELECT * FROM {table}').fetchall(), [])
        self.publish()
        self.restart('complete')
        self.restart('complete')

    def test_committed_but_incomplete_or_ambiguous(self):
        self.dest.write_bytes(PAYLOAD)
        for index, change in enumerate((
            'DELETE FROM imports',
            "UPDATE imports SET status='processing'",
            "UPDATE imports SET status='failed'",
            "UPDATE imports SET canonical_download_id='other'",
            "UPDATE imports SET source_path='other'",
            "UPDATE imports SET dest_path='other'",
            'INSERT INTO imports SELECT * FROM imports',
            'DELETE FROM media_files',
            'DELETE FROM file_episode_map',
            "UPDATE titles SET library_id='other'",
            'UPDATE titles SET deleted_at=CURRENT_TIMESTAMP',
            "UPDATE episodes SET title_id='other'",
            "UPDATE media_files SET title_id='other'",
            "UPDATE media_files SET file_path='other'",
            "UPDATE media_files SET role='extra'",
            "UPDATE media_files SET scan_status='review_required'",
            "UPDATE file_episode_map SET role='extra'",
            "UPDATE file_episode_map SET episode_id='other'",
            'INSERT INTO file_episode_map SELECT * FROM file_episode_map',
            "INSERT INTO file_episode_map VALUES('file','other','extra')",
            "INSERT INTO media_files SELECT 'second',title_id,file_path,role,scan_status,created_at FROM media_files",
        )):
            with self.subTest(change=change):
                self.seed(self.donor.parent / f"case-{index}.db")
                self.publish(change=change)
                self.restart()

    def test_committed_receipt_does_not_prove_bytes(self):
        self.publish()
        self.restart()
        self.dest.write_bytes(PAYLOAD[:5])
        self.restart()
        self.dest.write_bytes(b'x' * len(PAYLOAD))
        self.restart()
        self.dest.write_bytes(PAYLOAD)
        self.restart('complete')
        self.dest.with_name('duplicate.mkv').write_bytes(PAYLOAD)
        self.restart()


if __name__ == '__main__':
    unittest.main()
