"""Root-only custody operations. Never edit a service database or media file."""
import fcntl
import json
import os
import runpy
import sqlite3
import sys
import tempfile
from pathlib import Path

ROOT = Path('/var/lib/media-pipeline')


def publish(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, mode='w', delete=False) as out:
        json.dump(data, out)
        out.flush()
        os.fsync(out.fileno())
    os.replace(out.name, path)
    directory = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def monitored(db, scope):
    episode = scope['episodeId']
    title = scope['titleId']
    row = db.execute('''SELECT monitored FROM titles WHERE id=? AND library_id=?
                        AND deleted_at IS NULL''', (title, scope['libraryId'])).fetchone()
    if row and episode is not None:
        row = db.execute('SELECT monitored FROM episodes WHERE title_id=? AND id=?',
                         (title, episode)).fetchone()
    if not row or row[0] not in (0, 1):
        raise ValueError('scope no longer resolves in this library')
    return row[0]


def deletion(root, db, api, action, scope):
    """Consume an operator-attested exact intent, result or explicit re-request."""
    if set(scope) != {'libraryId', 'titleId', 'episodeId', 'eventId'} or not all(
        isinstance(v, str) and v.strip() or (k == 'episodeId' and v is None)
        for k, v in scope.items()
    ):
        raise ValueError('incomplete scope')
    key = scope['eventId']
    journal = root / 'deletion-events.json'
    with (root / 'deletion.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        events = json.loads(journal.read_text()) if journal.exists() else {}
        previous, original = events.get(key, (None, scope))
        if original != scope:
            raise ValueError('event identity conflict')
        if action == 'intent':
            if not previous:
                monitored(db, scope)
            action = previous or 'intent'
        elif action != previous and (previous, action) not in {
            ('intent', 'failure'), ('intent', 'success'), ('success', 'request'),
            ('done', 'request'), ('intent', 'request'),
        }:
            if previous == 'done' and action == 'success':
                action = previous
            else:
                raise ValueError('out-of-order deletion event')
        events[key] = [action, scope]
        publish(journal, events)
        publish(root / 'deletion-holds.json', [row for state, row in events.values()
                                               if state not in ('failure', 'request')])
        if action != 'success':
            return
        if monitored(db, scope):
            kind = 'Episode' if scope['episodeId'] else 'Title'
            field = kind.lower() + 'Id'
            result = api.mutate('set' + kind + 'Monitored', 'Set' + kind + 'MonitoredInput',
                                {field: scope[field], 'monitored': False}, 'id monitored')
            if result != {'id': scope[field], 'monitored': False} or monitored(db, scope):
                raise ValueError('unmonitor not confirmed; hold retained')
        events[key][0] = 'done'
        publish(journal, events)


def database(name):
    return sqlite3.connect('file:/var/lib/' + name + '.db?mode=ro', uri=True)


def audit(db, jellyfin, media):
    """Read-only. Reconciliation candidates are not authority to transfer history."""
    from collections import defaultdict
    disk = {}
    folders = []
    def fail(error):
        raise error
    for directory, dirs, names in os.walk(media, onerror=fail):
        folder = Path(directory)
        folders.extend(str(folder / name) for name in dirs)
        for name in names:
            file = folder / name
            disk[str(file)] = None if file.is_symlink() else file.stat().st_size
    roots = {Path(p): owner for owner, p in db.execute('SELECT library_id,path FROM library_roots')}
    titles = {}
    for key, owner, name, path in db.execute('SELECT id,library_id,name,folder_path FROM titles WHERE deleted_at IS NULL'):
        folder = Path(path) if path else None
        root = next((p for p in folder.parents if p in roots), None) if path else None
        valid = path in folders and root is not None and roots[root] == owner
        titles[key] = dict(name=name, library=owner, folder=path, owned=valid)
    episodes = {key: dict(title=title, monitored=monitored, files=[]) for key, title, monitored
                in db.execute('SELECT id,title_id,monitored FROM episodes')}
    links = defaultdict(list)
    for file, episode in db.execute('SELECT file_id,episode_id FROM file_episode_map'):
        links[file].append(episode)
    files = {}
    for key, title, path, size in db.execute('SELECT id,title_id,file_path,size_bytes FROM media_files'):
        t = titles.get(title)
        valid = bool(t and t['owned'] and Path(t['folder']) in Path(path).parents
                     and size and disk.get(path) == size)
        for episode in links[key]:
            if episode not in episodes or episodes[episode]['title'] != title:
                valid = False
        if valid:
            for episode in links[key]:
                episodes[episode]['files'].append(key)
        files[path] = dict(id=key, title=title, valid=valid, episodes=links[key], jellyfin=[])
    history = dict(jellyfin.execute('SELECT ItemId,count(*) FROM UserData GROUP BY ItemId'))
    missing = []
    candidates = defaultdict(list)
    unmatched = []
    for item, path, season, episode, kind in jellyfin.execute('''
            SELECT Id,Path,ParentIndexNumber,IndexNumber,Type FROM BaseItems
            WHERE Type LIKE '%.Episode' OR Type LIKE '%.Movie' '''):
        if not path or media not in Path(path).parents:
            continue
        relative = Path(path).relative_to(media).parts
        identity = (kind, season, episode)
        if path not in disk:
            missing.append((item, path, identity))
        elif path not in files:
            unmatched.append(path)
        else:
            files[path]['jellyfin'].append(item)
            if files[path]['valid'] and len(relative) >= 4 and relative[1] in ('simon', 'family', 'laure'):
                old = media.joinpath(relative[0], *relative[2:])
                candidates[str(old), identity].append(item)
    stale = []
    for item, path, identity in missing:
        matches = candidates[path, identity]
        stale.append(dict(item=item, path=path, history=history.get(item, 0),
                          candidate=matches[0] if len(matches) == 1 else None))
    return dict(titles=titles, folders=folders, files=files, disk=disk, episodes=episodes,
                stale=stale, unmanagedJellyfin=unmatched)


if __name__ == '__main__':
    if os.geteuid() != 0:
        raise PermissionError('root required')
    os.umask(0o077)
    db = database('scryer/scryer')
    _, common, action = sys.argv
    if action == 'audit':
        json.dump(audit(db, database('jellyfin/data/jellyfin'), Path('/srv/range/media')), sys.stdout)
    else:
        deletion(ROOT, db, runpy.run_path(common)['Scryer'].saved(), action, json.load(sys.stdin))
