"""Plan only: consume a custody audit and a matching offline Jellyfin backup."""
import argparse
import json
import sqlite3
import sys
from collections import Counter
from contextlib import closing
from pathlib import Path, PurePosixPath


EPISODE = 'MediaBrowser.Controller.Entities.TV.Episode'


def history(db, item):
    rows = {}
    for row in db.execute('SELECT * FROM UserData WHERE ItemId=?', (item,)):
        key = row['UserId'], row['CustomDataKey']
        if key in rows or not all(isinstance(part, str) for part in key):
            raise ValueError('ambiguous history key')
        rows[key] = dict(row)
    return rows


def compare(old, new):
    def payload(row):
        return json.dumps({k: v for k, v in row.items() if k != 'ItemId'}, sort_keys=True)

    pairs = []
    for key in sorted(old.keys() | new.keys()):
        if key not in old:
            status = 'new-only'
        elif key not in new:
            status = 'old-only'
        elif payload(old[key]) == payload(new[key]):
            status = 'identical'
        else:
            status = 'different'
        pairs.append(dict(comparison=status, old=old.get(key), new=new.get(key)))
    return pairs


def identity(db, item):
    row = db.execute('''SELECT Path,Type,ParentIndexNumber,IndexNumber
                        FROM BaseItems WHERE Id=?''', (item,)).fetchone()
    if not row:
        return None
    providers = {}
    for key, value in db.execute('''SELECT lower(ProviderId),ProviderValue FROM BaseItemProviders
            WHERE ItemId=? AND lower(ProviderId) IN ('tvdb','tmdb')''', (item,)):
        if key in providers or not value:
            raise ValueError('ambiguous episode provider')
        providers[key] = value
    return dict(item=item, path=row['Path'], kind=row['Type'], season=row['ParentIndexNumber'],
                episode=row['IndexNumber'], providers=providers)


def replacement(audit, new):
    if not new:
        return None
    path = new['path']
    file = audit['files'].get(path)
    if (not file or file['valid'] is not True or file['role'] != 'primary'
            or file['jellyfin'] != [new['item']] or len(file['episodes']) != 1
            or not audit['disk'].get(path)):
        return None
    title = audit['titles'][file['title']]
    key = file['episodes'][0]
    episode = audit['episodes'][key]
    if (title['owned'] is not True or not title['library'] or episode['title'] != file['title']
            or episode['files'] != [file['id']] or PurePosixPath(title['folder']) not in PurePosixPath(path).parents):
        return None
    return dict(library=title['library'], title=file['title'], episode=key, file=file['id'],
                folder=title['folder'], bytes=audit['disk'][path])


def exact(root, old, new):
    if not new or old['kind'] != EPISODE or new['kind'] != EPISODE:
        return False
    for key in ('season', 'episode'):
        if type(old[key]) is not int or old[key] < 0 or old[key] != new[key]:
            return False
    shared = old['providers'].keys() & new['providers'].keys()
    if not shared or any(old['providers'][key] != new['providers'][key] for key in shared):
        return False
    return any(new['path'] == str(root / owner / PurePosixPath(old['path']).relative_to(root))
               for owner in ('simon', 'laure', 'family'))


def plan(db, audit, root):
    paths = Counter(row[0] for row in db.execute('SELECT Path FROM BaseItems'))
    destinations = Counter(row['candidate'] for row in audit['stale'])
    items = []
    for stale in audit['stale']:
        path = PurePosixPath(stale['path'])
        if root not in path.parents:
            continue
        old = identity(db, stale['item'])
        if not old or old['path'] != str(path) or '..' in path.parts or str(path) in audit['disk']:
            raise ValueError('stale snapshot disagreement')
        new = identity(db, stale['candidate'])
        binding = replacement(audit, new)
        pairs = compare(history(db, stale['item']), history(db, stale['candidate']))
        if (not binding or not exact(root, old, new) or paths[str(path)] != 1
                or paths[new['path']] != 1 or destinations[stale['candidate']] != 1):
            decision = 'protect-identity'
        elif any(pair['comparison'] in ('old-only', 'different') for pair in pairs):
            decision = 'protect-history'
        else:
            decision = 'covered' if any(pair['old'] for pair in pairs) else 'no-old-history'
        items.append(dict(old=old, new=new, binding=binding, decision=decision, history=pairs))
    # Never let a filtered audit authorize a scan across omitted episodes.
    missing = Counter(item for item, path in db.execute('SELECT Id,Path FROM BaseItems WHERE Type=?',
                                                        (EPISODE,))
                      if path and root in PurePosixPath(path).parents and path not in audit['disk'])
    complete = missing == Counter(row['old']['item'] for row in items)
    return dict(root=str(root), items=items, counts=Counter(item['decision'] for item in items),
                complete=complete, operations=operations(items) if complete else [])


def operations(items):
    # LibraryMonitor may rescan siblings: a protected item vetoes the batch.
    if not items or any(row['decision'] not in ('covered', 'no-old-history') for row in items):
        return []
    reads = [dict(method='GET', path='/Items/' + row['new']['item']) for row in items]
    updates = [dict(Path=row['old']['path'], UpdateType='Deleted') for row in items]
    return reads + [dict(method='POST', path='/Library/Media/Updated', body=dict(Updates=updates))]


def verify(db, audit, root, before):
    items = before['items']
    if (not before['complete'] or before['root'] != str(root) or not operations(items)
            or operations(items) != before['operations']):
        return dict(verified=False, reason='protected or inconsistent plan')
    failed = []
    for row in items:
        old, new = row['old'], row['new']
        current = identity(db, new['item'])
        expected = [pair['new'] for pair in row['history']]
        actual = [record for _, record in sorted(history(db, new['item']).items())]
        if (current != new or not exact(root, old, new)
                or replacement(audit, current) != row['binding']
                or old['path'] in audit['disk']
                or db.execute('SELECT 1 FROM BaseItems WHERE Id=? OR Path=?',
                              (old['item'], old['path'])).fetchone()
                or history(db, old['item']) or actual != expected):
            failed.append(old['item'])
    return dict(verified=not failed, failed=failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('backup', type=Path)
    parser.add_argument('tv_root', type=PurePosixPath)
    parser.add_argument('--verify', type=Path)
    args = parser.parse_args()
    backup = args.backup.resolve(strict=True)
    if not args.tv_root.is_absolute() or any(Path(str(backup) + suffix).exists()
                                             for suffix in ('-wal', '-journal', '-shm')):
        parser.error('use an absolute TV root and a standalone offline backup')
    with closing(sqlite3.connect(backup.as_uri() + '?mode=ro&immutable=1', uri=True)) as db:
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA trusted_schema=OFF')
        audit = json.load(sys.stdin)
        if args.verify:
            result = verify(db, audit, args.tv_root, json.loads(args.verify.read_text()))
            json.dump(result, sys.stdout)
            return 0 if result['verified'] else 1
        json.dump(plan(db, audit, args.tv_root), sys.stdout)


if __name__ == '__main__':
    sys.exit(main())
