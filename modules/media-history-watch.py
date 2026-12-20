#!/usr/bin/env -S nix shell nixpkgs#python3 --command python3 -I
"""Protect an operator-selected set of stale keys. Never follow playback changes."""
import argparse
from contextlib import closing, contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import runpy
import sqlite3
import stat
import sys
import time


guard = runpy.run_path(str(Path(__file__).with_name('media-custody-guard.py')))
encode = guard['encode']
LIMIT = guard['LIMIT']


def require(condition):
    if not condition:
        raise ValueError('incomplete or unsafe input')


@contextmanager
def private(path):
    require(path.absolute() == path.resolve(strict=True))
    fd = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        require(info.st_uid == os.getuid() and info.st_mode == stat.S_IFDIR | 0o700)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield fd
    finally:
        os.close(fd)


def read(path, mode):
    info = path.lstat()
    require(info.st_uid == os.getuid() and info.st_mode == stat.S_IFREG | mode
            and info.st_nlink == 1 and info.st_size <= LIMIT)
    return json.loads(path.read_bytes())


def initialize(directory, backup):
    # Require the offline guard's full integrity and coverage checks, but
    # persist only explicitly reviewed stale items, never their replacements.
    with private(directory) as fd:
        require(os.listdir(fd) == ['scope.json'])
        scope = read(directory / 'scope.json', 0o600)
        require(type(scope) is list and scope)
        snapshot = guard['capture'](backup)
        selected = {}
        for spec in scope:
            item = spec['item']
            entry = snapshot['items'][item]
            require(item not in selected and spec['path'] and spec['path'] == entry['identity']['path']
                    and type(spec['history']) is int and spec['history'] == len(entry['rows']))
            selected[item] = entry
        payload = dict(version=1, created=int(time.time()), columns=snapshot['columns'], items=selected)
        data = encode(dict(payload=payload, sha256=hashlib.sha256(encode(payload)).hexdigest()))
        require(len(data) <= LIMIT)
        # Exclusive creation: even a torn publication blocks reinitialization.
        with os.fdopen(os.open('baseline.json', os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                               0o400, dir_fd=fd), 'wb') as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        os.fsync(fd)


def baseline(directory):
    with private(directory) as fd:
        require(set(os.listdir(fd)) == {'scope.json', 'baseline.json'})
        archive = read(directory / 'baseline.json', 0o400)
        data = archive['payload']
        require(hashlib.sha256(encode(data)).hexdigest() == archive['sha256'])
        require(data['version'] == 1 and data['items'] and guard['FIELDS'] <= set(data['columns']))
        scope = read(directory / 'scope.json', 0o600)
        require(len(scope) == len(data['items']) and {s['item'] for s in scope} == set(data['items']))
        for spec in scope:
            entry = data['items'][spec['item']]
            require(entry['identity']['path'] == spec['path'] and entry['rows']
                    and len(guard['index'](entry)) == len(entry['rows']) == spec['history'])
            for row in entry['rows']:
                require(sorted(row) == data['columns'] and row['ItemId'] == spec['item'])
        return data


def inspect(db, data):
    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_schema WHERE type='table' AND rootpage>0")}
    require({'UserData', 'BaseItems', 'BaseItemProviders'} <= tables)
    require(sorted(r[1] for r in db.execute('PRAGMA table_xinfo(UserData)')) == data['columns'])
    # Check table and index consistency without crawling the entire media catalog.
    # An index lookup and count using the same broken index can agree on a loss.
    require([r[0] for r in db.execute('PRAGMA integrity_check(UserData)')] == ['ok'])
    # Validate provider schema even when every protected item disappeared.
    db.execute('SELECT ItemId,ProviderId,ProviderValue FROM BaseItemProviders LIMIT 0')
    protected = missing = drift = 0
    for item, entry in data['items'].items():
        expected = guard['index'](entry)
        count, = db.execute('SELECT count(*) FROM UserData WHERE ItemId=?', (item,)).fetchone()
        rows = guard['reconcile']['history'](db, item)
        require(len(rows) == count and all(r['ItemId'] == item and r['UserId'] for r in rows.values()))
        matches, = db.execute('SELECT count(*) FROM BaseItems WHERE Id=?', (item,)).fetchone()
        identity = guard['reconcile']['identity'](db, item)
        require(matches == int(identity is not None) and (identity or not rows))
        protected += len(expected)
        missing += len(expected.keys() - rows.keys())
        drift += int(identity is not None and identity != entry['identity'])
    return dict(protectedKeys=protected, missingKeys=missing, identityDrift=drift)


def compare(source, data):
    # mode=ro alone can still create or update SQLite's shared-memory file.
    # Require a read-only view, including pre-existing WAL sidecars.
    source = source.absolute()
    require(source == source.resolve(strict=True) and not os.access(source.parent, os.W_OK))
    files = [source, Path(str(source) + '-wal'), Path(str(source) + '-shm')]
    before = [p.lstat() for p in files]
    require(all(stat.S_ISREG(s.st_mode) and not os.access(p, os.W_OK) for p, s in zip(files, before)))
    with closing(sqlite3.connect(source.as_uri() + '?mode=ro', uri=True, timeout=2)) as db:
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('PRAGMA query_only=ON')
        db.execute('PRAGMA temp_store=MEMORY')
        db.execute('BEGIN')
        require(db.execute('PRAGMA journal_mode').fetchone()[0] == 'wal')
        result = inspect(db, data)
        require(all(os.path.samestat(s, p.lstat()) for p, s in zip(files, before)))
        return result


def publish(fd, status):
    # A fixed scratch name bounds storage even if the unit is killed repeatedly.
    flags = os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open('pending', flags, 0o600, dir_fd=fd), 'wb') as out:
        info = os.fstat(out.fileno())
        require(info.st_uid == os.getuid() and info.st_mode == stat.S_IFREG | 0o600 and info.st_nlink == 1)
        out.truncate(0)
        out.write(encode(dict(version=1, checkedAt=int(time.time()), **status)) + b'\n')
        out.flush()
        os.fsync(out.fileno())
    os.replace('pending', 'status.json', src_dir_fd=fd, dst_dir_fd=fd)
    os.fsync(fd)


def check(directory, source, output):
    with private(output) as fd:
        files = set(os.listdir(fd))
        require(files <= {'status.json', 'pending'})
        if 'status.json' in files:
            info = (output / 'status.json').lstat()
            require(info.st_uid == os.getuid() and info.st_mode == stat.S_IFREG | 0o600
                    and info.st_nlink == 1)
        publish(fd, dict(state='unknown'))
        counts = compare(source, baseline(directory))
        alert = bool(counts['missingKeys'] or counts['identityDrift'])
        publish(fd, dict(state='alert' if alert else 'ok', **counts))
        return int(alert)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument('--initialize', type=Path, metavar='STANDALONE_BACKUP')
    modes.add_argument('--check', nargs=2, type=Path, metavar=('LIVE_DB', 'STATUS_DIR'))
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.initialize:
            initialize(args.directory, args.initialize)
            return 0
        code = check(args.directory, *args.check)
        if code:
            print('Protected Jellyfin history missing or identity changed. Preserve backups.', file=sys.stderr)
        return code
    except Exception:
        print('Jellyfin history unknown. Check private baseline, snapshot access and status storage.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
