"""Compare standalone offline Jellyfin backups. Only the private archive is writable."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import runpy
import sqlite3
import stat
import sys
import tempfile
from contextlib import closing
from datetime import datetime, timezone


reconcile = runpy.run_path(str(Path(__file__).with_name('media-custody-reconcile.py')))
LIMIT = 32 * 1024**2
VERSIONS = 32
FIELDS = set('ItemId UserId CustomDataKey AudioStreamIndex IsFavorite LastPlayedDate Likes '
             'PlayCount PlaybackPositionTicks Played Rating SubtitleStreamIndex RetentionDate'.split())


def capture(backup):
    backup = backup.resolve(strict=True)
    if not backup.is_file() or any(os.path.lexists(str(backup) + suffix)
                                   for suffix in ('-wal', '-shm', '-journal')):
        raise ValueError('not standalone')
    with closing(sqlite3.connect(backup.as_uri() + '?mode=ro&immutable=1', uri=True)) as db:
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('PRAGMA query_only=ON')
        db.execute('BEGIN')
        columns = sorted(row['name'] for row in db.execute('PRAGMA table_info(UserData)'))
        if not FIELDS.issubset(columns) or [r[0] for r in db.execute('PRAGMA integrity_check')] != ['ok']:
            raise ValueError('incomplete backup')
        # Even a zero-row result must come from a complete catalog, not a
        # filtered view or a partial export without identity tables.
        tables = {row[0] for row in db.execute("SELECT name FROM sqlite_schema WHERE type='table'")}
        if not {'BaseItems', 'BaseItemProviders', 'UserData'} <= tables:
            raise ValueError('incomplete schema')
        if db.execute('SELECT Id FROM BaseItems GROUP BY Id HAVING count(*) > 1 LIMIT 1').fetchone():
            raise ValueError('ambiguous item')
        items = {}
        total = db.execute('SELECT count(*) FROM UserData').fetchone()[0]
        for item, count in db.execute('SELECT ItemId,count(*) FROM UserData GROUP BY ItemId'):
            identity = reconcile['identity'](db, item)
            rows = reconcile['history'](db, item)
            if (not isinstance(item, str) or not item or not identity or not identity['kind']
                    or len(rows) != count or any(not row['UserId'] or row['ItemId'] != item
                                                for row in rows.values())):
                raise ValueError('incomplete item')
            items[item] = dict(identity=identity, rows=[rows[key] for key in sorted(rows)])
        if sum(len(entry['rows']) for entry in items.values()) != total:
            raise ValueError('partial read')
        return dict(columns=columns, items=items)


def changes(previous, current):
    if previous['columns'] != current['columns']:
        raise ValueError('schema changed')
    missing, drift = {}, []
    changed = 0
    for item, old in previous['items'].items():
        new = current['items'].get(item)
        if new and old['identity'] != new['identity']:
            drift.append(item)
        for pair in reconcile['compare'](index(old), index(new)):
            if pair['comparison'] == 'old-only':
                row = pair['old']
                missing.setdefault(item, []).append([row['UserId'], row['CustomDataKey']])
            elif pair['comparison'] == 'different':
                changed += 1
    return dict(missing=missing, identityDrift=drift, changed=changed)


def index(entry):
    return {(r['UserId'], r['CustomDataKey']): r for r in entry['rows']} if entry else {}


def encode(data):
    return json.dumps(data, sort_keys=True, separators=(',', ':'), allow_nan=False).encode()


def load(path):
    info = path.lstat()
    if (info.st_uid != os.getuid() or info.st_mode != stat.S_IFREG | 0o600
            or info.st_nlink != 1 or info.st_size > LIMIT):
        raise ValueError('unsafe archive')
    archive = json.loads(path.read_bytes())
    versions = archive['versions']
    if (archive['format'] != 1 or not 0 < len(versions) <= VERSIONS
            or archive['sha256'] != hashlib.sha256(encode(versions)).hexdigest()):
        raise ValueError('invalid archive')
    return versions


def publish(directory, path, versions):
    data = encode(dict(format=1, versions=versions, sha256=hashlib.sha256(encode(versions)).hexdigest()))
    if len(data) > LIMIT or len(versions) > VERSIONS:
        raise OverflowError
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            os.replace(tmp.name, path)
            os.fsync(directory)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def check(directory, path, backup, initialize):
    fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
    info = os.fstat(directory)
    if info.st_uid != os.getuid() or info.st_mode != stat.S_IFDIR | 0o700:
        raise ValueError('private directory required')
    if set(os.listdir(directory)) != (set() if initialize else {path.name}):
        raise ValueError('unexpected archive state')
    versions = [] if initialize else load(path)
    snapshot = capture(backup)
    if initialize and not snapshot['items']:
        raise ValueError('empty baseline')
    if initialize or encode(versions[-1]['snapshot']) != encode(snapshot):
        delta = {} if initialize else changes(versions[-1]['snapshot'], snapshot)
        versions.append(dict(at=datetime.now(timezone.utc).isoformat(), snapshot=snapshot, delta=delta))
        publish(directory, path, versions)
    incidents = []
    for number, version in enumerate(versions, 1):
        delta = version['delta']
        lost = sum(map(len, delta.get('missing', {}).values()))
        drift = len(delta.get('identityDrift', []))
        if lost or drift:
            incidents.append(dict(before=number-1, after=number, missingRows=lost, identityDrift=drift))
    print(json.dumps(dict(version=len(versions), incidents=incidents)))
    if incidents:
        print('History loss or identity drift: retain both backups. Review the numbered versions and '
              'delta in private history.json. Do not rescan or restore automatically.', file=sys.stderr)
        return 1
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('backup', type=Path)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--initialize', action='store_true')
    args = parser.parse_args()
    try:
        directory = os.open(args.directory, os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            return check(directory, args.directory / 'history.json', args.backup, args.initialize)
        finally:
            os.close(directory)
    except OverflowError:
        print('History archive full: preserve the archive and both backups for manual review.', file=sys.stderr)
    except (ValueError, TypeError, KeyError, OSError, sqlite3.Error, RecursionError):
        print('History unknown: keep backups. Check standalone DB integrity/schema, private directory, '
              'lock, free space and archive integrity. Do not reset the baseline.', file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main())
