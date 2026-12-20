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


if __name__ == '__main__':
    if os.geteuid() != 0:
        raise PermissionError('root required')
    os.umask(0o077)
    db = database('scryer/scryer')
    _, common, action = sys.argv
    deletion(ROOT, db, runpy.run_path(common)['Scryer'].saved(), action, json.load(sys.stdin))
