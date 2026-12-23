"""Only creates new, private, synthetic Scryer 0.21.15 catalogs."""
from contextlib import closing
from hashlib import sha256
import os
from pathlib import Path
import sqlite3


SLOTS = [f'{n}' for n in (*range(1501, 1509), *range(1804, 1811))]
AFTER = [('f' + slot, slot, 0, 'primary') for slot in SLOTS]
EXTRA = [('f1501', slot, 0, 'additional') for slot in SLOTS[1:8]] + [
    ('f1804', slot, 0, 'primary' if slot in ('1805', '1806') else 'additional') for slot in SLOTS[9:]]
BEFORE = sorted(EXTRA + [(file, slot, 0, 'additional' if slot in ('1805', '1806') else 'primary')
                         for file, slot, _, _ in AFTER])


def snapshot(db):
    return {table: db.execute(f'SELECT * FROM "{table}" ORDER BY 1,2').fetchall()
            for table, in db.execute("SELECT name FROM sqlite_schema WHERE type='table'")}


def seed(db, folder):
    baseline = Path('0254_baseline.sql').read_bytes()
    if sha256(baseline).hexdigest() != '2cf48ac319865398e44b9900a4927dc8ec677f6104fe447befa2619af0279951':
        raise ValueError('unexpected Scryer schema')
    db.executescript('BEGIN; PRAGMA defer_foreign_keys=ON;\n' + baseline.decode() + '\nCOMMIT;')
    db.execute("INSERT INTO libraries VALUES ('l','series','Fixture','fixture',1,'now','now')")
    db.execute("INSERT INTO library_roots VALUES ('r','l',?,?,1,'now','now',NULL)", (str(folder.parent),)*2)
    for title in ('Fixture', 'foreign'):
        db.execute('''INSERT INTO titles(id,name,facet,created_at,root_folder_id,folder_path,library_id)
            VALUES (?,?,'series','now','r',?,'l')''', (title, title, str(folder.parent / title)))
    for slot in SLOTS + ['outside']:
        title = 'foreign' if slot == 'outside' else 'Fixture'
        file = 'outside' if title == 'foreign' else 'f' + slot
        path = folder.parent / title / f'{title}.S{slot[:2]}E{slot[2:]}.mkv'
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(slot.encode())
        db.execute('''INSERT INTO episodes(id,title_id,episode_type,season_number,episode_number,created_at,tvdb_id)
            VALUES (?,?,'standard',?,?,'now',?)''', (slot, title, slot[:2], slot[2:], slot))
        db.execute('''INSERT INTO media_files(id,title_id,file_path,size_bytes,created_at)
            VALUES (?,?,?,?,'now')''', (file, title, str(path), path.stat().st_size))
        db.execute('''INSERT INTO subtitle_downloads(id,media_file_id,title_id,episode_id,language,provider,
            file_path,downloaded_at) VALUES (?,?,?,?,'en','test',?,'now')''', (file, file, title, slot, str(path)+'.srt'))
        db.execute('''INSERT INTO wanted_items(id,title_id,episode_id,media_type,status,created_at,updated_at)
            VALUES (?,?,?,'episode','completed','now','now')''', (file, title, slot))
    db.executemany('INSERT INTO file_episode_map VALUES (?,?,?,?)', BEFORE)


class Fixture:
    def __init__(self, directory):
        self.path = directory / 'synthetic.db'
        self.path.touch(mode=0o600, exist_ok=False)
        self.folder = directory / 'Fixture'
        with closing(self.open()) as db:
            db.execute('PRAGMA journal_mode=WAL')
            seed(db, self.folder)
            self.original = snapshot(db)
        self.disk = self.inventory()

    def open(self):
        db = sqlite3.connect(self.path, isolation_level=None, timeout=1)
        db.execute('PRAGMA foreign_keys=ON')
        return db

    def inventory(self):
        result = {}
        for path in self.folder.iterdir():
            if path.is_symlink() or not path.is_file() or path.resolve() != path:
                raise ValueError('unexpected alias')
            st = path.stat()
            result[path.name] = (st.st_dev, st.st_ino, st.st_mtime_ns, path.read_bytes())
        return result

    def transition(self, *, reverse=False, crash=None):
        before, after = (AFTER, BEFORE) if reverse else (BEFORE, AFTER)
        with closing(self.open()) as db, db:
            db.execute('BEGIN IMMEDIATE')

            def verify(graph):
                if self.inventory() != self.disk or snapshot(db) != dict(self.original, file_episode_map=graph):
                    raise ValueError('not the exact synthetic graph and files')

            verify(before)
            remove = [('DELETE FROM file_episode_map WHERE file_id=? AND episode_id=? AND is_filler=? AND role=?', r)
                      for r in EXTRA]
            insert = [('INSERT INTO file_episode_map VALUES (?,?,?,?)', r) for r in EXTRA]
            role = 'additional' if reverse else 'primary'
            promote = [('UPDATE file_episode_map SET role=? WHERE file_id=? AND episode_id=?', (role, 'f'+s, s))
                       for s in ('1805', '1806')]
            for step, (sql, args) in enumerate(promote + insert if reverse else remove + promote, 1):
                if db.execute(sql, args).rowcount != 1:
                    raise ValueError('unexpected mapping count')
                if step == crash:
                    os._exit(73)
            verify(after)
