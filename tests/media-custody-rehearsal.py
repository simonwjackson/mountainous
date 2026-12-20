"""Synthetic only. Run beside the pinned baseline and media_file_store.rs. No DB argument."""
from contextlib import closing
from hashlib import sha256
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import unittest

from scryer_fixture import AFTER, BEFORE, EXTRA, Fixture, snapshot


class Rehearsal(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.fixture = Fixture(Path(directory.name))

    def check(self, graph):
        with closing(self.fixture.open()) as db:
            self.assertEqual(snapshot(db), dict(self.fixture.original, file_episode_map=graph))
            self.assertEqual(db.execute('PRAGMA foreign_key_check').fetchall(), [])
            self.assertEqual(db.execute('PRAGMA integrity_check').fetchall(), [('ok',)])

    def test_commit_then_reverse(self):
        self.check(BEFORE)
        self.fixture.transition()
        self.check(AFTER)
        self.assertEqual(len(AFTER), 15)
        with closing(self.fixture.open()) as db:
            pairs = db.execute("""SELECT f.file_path,e.season_number,e.episode_number
                FROM file_episode_map m JOIN media_files f ON f.id=m.file_id
                JOIN episodes e ON e.id=m.episode_id AND e.title_id=f.title_id
                WHERE m.role='primary' AND f.title_id='Fixture'""").fetchall()
            self.assertEqual(len({path for path, _, _ in pairs}), 15)
            self.assertEqual(len({(season, number) for _, season, number in pairs}), 15)
            for path, season, number in pairs:
                self.assertEqual(Path(path).read_text(), season + number)
                self.assertEqual(Path(path).name, f'Fixture.S{season}E{number}.mkv')
        self.fixture.transition(reverse=True)
        self.check(BEFORE)

    def test_native_reuse_and_scan_inserts(self):
        source = Path('media_file_store.rs').read_bytes()
        self.assertEqual(sha256(source).hexdigest(), 'd07615c596b099e22671d966599523abe20e9025f7c00c8790136d0959d88b86')
        rust = source.decode()

        def function(name):
            start = rust.index('fn ' + name + '(')
            end = '\n    }' if name == 'link_file_to_episode' else '\n}'
            return rust[start:rust.index(end, start) + len(end)]

        # Compile the original reuse predicate. Only the input structs are reduced.
        probe = '''
struct InsertMediaFileInput { title_id: String, original_file_path: Option<String> }
struct StoredMediaFileOwnership { title_id: String, original_file_path: Option<String>,
    episode_ids: Vec<String>, series_movie_link_ids: Vec<String> }
struct MediaFileAssociations { episode_ids: Vec<String>, series_movie_link_ids: Vec<String> }
fn main() {
    let input = InsertMediaFileInput { title_id: "Fixture".into(), original_file_path: None };
    for (first, last) in [(1501,1508), (1804,1810)] {
        let stored = StoredMediaFileOwnership { title_id: input.title_id.clone(), original_file_path: None,
            episode_ids: vec![first.to_string()], series_movie_link_ids: vec![] };
        for (ids, accepted) in [(stored.episode_ids.clone(), true),
            ((first..=last).map(|e| e.to_string()).collect(), true), (vec![last.to_string()], false)] {
            let request = MediaFileAssociations { episode_ids: ids, series_movie_link_ids: vec![] };
            assert_eq!(import_destination_ownership_matches(&input, &request, &stored), accepted);
        }
    }
}
''' + function('media_file_path_match_key') + function('import_destination_ownership_matches')
        binary = self.fixture.path.parent / 'probe'
        subprocess.run(['rustc', '--edition=2024', '-Ccodegen-units=1', '-', '-o', binary],
                       input=probe, text=True, check=True, timeout=12)
        subprocess.run([binary], check=True, timeout=3)

        def insertion(name):
            sql, = re.findall(r'"(INSERT INTO file_episode_map [^"]+)"', function(name))
            return ' '.join(sql.split()).replace('{}', '?')

        sql = insertion('reconcile_media_file_associations_tx')
        self.assertEqual(sql, insertion('link_file_to_episode'))
        self.fixture.transition()
        exact = [(f, e) for f, e, _, _ in AFTER]
        broad = [(f, e) for f, e, _, _ in EXTRA]
        with closing(self.fixture.open()) as db:
            db.executemany(sql, exact)
            self.check(AFTER)
            db.execute('BEGIN')
            db.executemany(sql, broad)
            regrown = [(f, e, 0, 'additional') for f, e in broad]
            self.assertEqual(snapshot(db)['file_episode_map'], sorted(AFTER + regrown))
            db.rollback()
            # Negative control only: freeze the known synthetic pairs on this connection.
            db.execute('CREATE TEMP TABLE allowed AS SELECT file_id,episode_id FROM file_episode_map')
            db.execute('''CREATE TEMP TRIGGER freeze BEFORE INSERT ON main.file_episode_map
                WHEN NOT EXISTS (SELECT 1 FROM allowed WHERE file_id=NEW.file_id AND episode_id=NEW.episode_id)
                BEGIN SELECT RAISE(ABORT,'unexpected association'); END''')
            db.executemany(sql, exact)
            for pair in broad:
                with self.assertRaisesRegex(sqlite3.IntegrityError, 'unexpected association'):
                    db.execute(sql, pair)
            self.check(AFTER)

    def test_writer_process_dies_without_closing(self):
        for step in range(1, 16):
            pid = os.fork()
            if pid == 0:
                self.fixture.transition(crash=step)
                os._exit(1)
            self.assertEqual(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]), 73)
            self.check(BEFORE)

    def test_refuse_modified_graph_or_ownership(self):
        for sql in (
            "DELETE FROM file_episode_map WHERE file_id='f1805'",
            "UPDATE media_files SET title_id='foreign' WHERE id='f1805'",
            "UPDATE episodes SET title_id='foreign' WHERE id='1805'",
            "UPDATE episodes SET episode_number='5' WHERE id='1806'",
            "UPDATE media_files SET role='additional' WHERE id='f1806'",
            "UPDATE file_episode_map SET is_filler=1 WHERE file_id='f1501'",
            "INSERT INTO file_episode_map(file_id,episode_id) VALUES ('outside','1805')",
            "INSERT INTO file_episode_map(file_id,episode_id) VALUES ('f1805','outside')",
            "UPDATE media_files SET file_path='Fixture.S18E05E06.mkv' WHERE id='f1805'",
        ):
            with self.subTest(sql=sql), tempfile.TemporaryDirectory() as directory:
                fixture = Fixture(Path(directory))
                with closing(fixture.open()) as db:
                    db.execute(sql)
                    changed = snapshot(db)
                    with self.assertRaises(ValueError):
                        fixture.transition()
                    self.assertEqual(snapshot(db), changed)

    def test_rollback_refuses_later_changes(self):
        self.fixture.transition()
        with closing(self.fixture.open()) as db:
            db.execute("UPDATE wanted_items SET status='wanted' WHERE episode_id='1806'")
            changed = snapshot(db)
            with self.assertRaises(ValueError):
                self.fixture.transition(reverse=True)
            self.assertEqual(snapshot(db), changed)

    def test_refuse_disk_drift(self):
        for fault in ('missing', 'changed', 'duplicate', 'multi', 'symlink', 'same-bytes-new-inode'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as directory:
                fixture = Fixture(Path(directory))
                file = fixture.folder / 'Fixture.S18E05.mkv'
                content = file.read_bytes()
                if fault == 'changed':
                    file.write_bytes(b'x' * len(content))
                elif fault == 'duplicate':
                    file.with_suffix('.mp4').write_bytes(content)
                elif fault == 'multi':
                    file.write_bytes(content + b'1806')
                else:
                    moved = file.rename(Path(directory) / 'moved')
                    if fault == 'symlink':
                        file.symlink_to(moved)
                    if fault == 'same-bytes-new-inode':
                        file.write_bytes(content)
                with self.assertRaises(ValueError):
                    fixture.transition()


if __name__ == '__main__':
    if len(sys.argv) != 1 or not __debug__:
        raise SystemExit('no arguments or optimized execution')
    unittest.main(verbosity=2)
