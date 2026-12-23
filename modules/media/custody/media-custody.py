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

def history_snapshot(jellyfin, item):
    # ItemId is a cascading FK. Preserve every custom key, not one row per user.
    cursor = jellyfin.execute('SELECT * FROM UserData WHERE ItemId=?', (item,))
    return [dict(zip((d[0] for d in cursor.description), row)) for row in cursor]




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


def project_holds(root, events):
    publish(root / 'deletion-holds.json', [row for state, row in events.values()
                                          if state not in ('failure', 'request')])


def reconcile_holds(root):
    # Events commit before the hold projection. Never discard a conflicting
    # hold just because its journal record is missing.
    with (root / 'deletion.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        journal = root / 'deletion-events.json'
        path = root / 'deletion-holds.json'
        events = json.loads(journal.read_text()) if journal.exists() else {}
        for row in json.loads(path.read_text()) if path.exists() else []:
            if row['eventId'] not in events or events[row['eventId']][1] != row:
                raise ValueError('hold conflicts with event journal')
        if events:
            project_holds(root, events)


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
        project_holds(root, events)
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
    for key, owner, name, path, facet in db.execute('SELECT id,library_id,name,folder_path,facet FROM titles WHERE deleted_at IS NULL'):
        folder = Path(path) if path else None
        root = next((p for p in folder.parents if p in roots), None) if path else None
        valid = path in folders and root is not None and roots[root] == owner
        titles[key] = dict(name=name, library=owner, folder=path, owned=valid, facet=facet)
    episodes = {key: dict(title=title, monitored=monitored, files=[]) for key, title, monitored
                in db.execute('SELECT id,title_id,monitored FROM episodes')}
    links = defaultdict(list)
    for file, episode in db.execute('SELECT file_id,episode_id FROM file_episode_map WHERE role=\'primary\''):
        links[file].append(episode)
    files = {}
    for key, title, path, size, role in db.execute('SELECT id,title_id,file_path,size_bytes,role FROM media_files'):
        t = titles.get(title)
        valid = bool(role == 'primary' and t and t['owned']
                     and (t['facet'] == 'movie' or links[key]) and Path(t['folder']) in Path(path).parents
                     and size and disk.get(path) == size)
        for episode in links[key]:
            if episode not in episodes or episodes[episode]['title'] != title:
                valid = False
        if valid:
            for episode in links[key]:
                episodes[episode]['files'].append(key)
        files[path] = dict(id=key, title=title, role=role, valid=valid, episodes=links[key], jellyfin=[])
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


def staging(db, base):
    """Correlate exact checkpoints separately from names; neither authorizes removal."""
    from collections import defaultdict
    targets = defaultdict(list)
    names = defaultdict(list)
    for key, outcome, target, release in db.execute('''
        SELECT download_id,outcome,json_extract(payload_checkpoint,'$.target'),source_title
        FROM download_cleanup'''):
        targets[target].append([key, outcome])
        if not target:
            names[release].append(key)
    jobs = {}
    for client in ('nzbfast', 'completed'):
        root = base / client
        if not root.exists():
            continue
        if root.resolve(strict=True) != root:
            raise ValueError('unexpected staging alias')
        for category in root.iterdir():
            if category.is_symlink() or not category.is_dir():
                continue
            for job in category.iterdir():
                if job.is_symlink() or not job.is_dir():
                    continue
                inventory = {}
                for file in job.rglob('*'):
                    if file.is_symlink():
                        inventory[str(file.relative_to(job))] = None
                    elif file.is_file():
                        inventory[str(file.relative_to(job))] = file.stat().st_blocks * 512
                jobs[str(job)] = dict(receipt=targets[str(job)], nameOnly=names[job.name],
                                      files=inventory)
    return jobs


def episode_role_review(db):
    """Report non-singleton mappings without granting authority to additional links."""
    files = {}
    for key, title, episode, role, season, number, primary in db.execute('''
        SELECT f.id,f.title_id,m.episode_id,m.role,e.season_number,e.episode_number,p.file_id
        FROM media_files f JOIN titles t ON t.id=f.title_id
        LEFT JOIN file_episode_map m ON m.file_id=f.id
        LEFT JOIN episodes e ON e.id=m.episode_id AND e.title_id=f.title_id
        LEFT JOIN file_episode_map p ON p.episode_id=m.episode_id AND p.role='primary'
        WHERE f.role='primary' AND t.deleted_at IS NULL AND t.facet='series'
        ORDER BY f.id,m.episode_id'''):
        row = files.setdefault(key, dict(file=key, title=title, links=[]))
        if episode is not None:
            row['links'].append(dict(episode=episode, role=role, season=season, number=number, primary=primary))
    review = []
    for row in files.values():
        links = row['links']
        count = sum(link['role'] == 'primary' for link in links)
        if count == len(links) == 1:
            continue
        if not links:
            issue = 'unlinked'
        elif not count:
            issue = 'additional-only'
        else:
            issue = 'multiple-primary' if count > 1 else 'mixed-roles'
        review.append(dict(row, issue=issue))
    return review


def report(db, jellyfin):
    result = audit(db, jellyfin, Path('/srv/range/media'))
    for stale in result["stale"]:
        stale["savedUserData"] = history_snapshot(jellyfin, stale["item"])
        if stale["candidate"]:
            stale["destinationUserData"] = history_snapshot(jellyfin, stale["candidate"])
    result['episodeRoleReview'] = episode_role_review(db)
    result['staging'] = staging(db, Path('/srv/basin/downloads/usenet'))
    result['processing'] = list(db.execute('''SELECT id,canonical_download_id,updated_at,
        import_transfer_phase,import_transfer_bytes,import_transfer_total_bytes FROM imports
        WHERE status='processing' '''))
    result['blocked'] = list(db.execute('''SELECT id,title_id,episode_id,tracked_state_at
        FROM download_submissions WHERE tracked_state='import_blocked' '''))
    result['missingMappings'] = list(db.execute('''SELECT id,title_id,episode_id FROM wanted_items w
        WHERE status='completed' AND NOT EXISTS (SELECT 1 FROM media_files m
        LEFT JOIN file_episode_map f ON f.file_id=m.id AND f.role='primary'
        WHERE m.title_id=w.title_id AND m.role='primary'
        AND (w.episode_id IS NULL OR w.episode_id=f.episode_id))'''))
    return result


def file_binding(db, path):
    rows = db.execute('''SELECT t.library_id,t.id,t.facet,t.folder_path,m.size_bytes,
        f.episode_id,m.id,m.role,f.role,e.season_number,e.episode_number,e.tvdb_id,e.tmdb_id
        FROM media_files m JOIN titles t ON t.id=m.title_id
        LEFT JOIN file_episode_map f ON f.file_id=m.id
        LEFT JOIN episodes e ON e.id=f.episode_id AND e.title_id=t.id
        WHERE t.deleted_at IS NULL AND m.file_path=?''', (path,)).fetchall()
    if len(rows) != 1:
        raise ValueError('ambiguous, missing or multi-episode mapping')
    owner, title, facet, folder, size, episode, key, role, link, season, number, tvdb, tmdb = rows[0]
    if role != 'primary' or not folder or not size:
        raise ValueError('not a primary file')
    if facet in ('series', 'anime'):
        count, = db.execute('SELECT count(*) FROM file_episode_map WHERE episode_id=?',
                            (episode,)).fetchone()
        if count != 1 or link != 'primary' or season is None or number is None:
            raise ValueError('missing or competing episode binding')
    elif (facet != 'movie' or episode or link or
          db.execute('SELECT count(*) FROM media_files WHERE title_id=?', (title,)).fetchone()[0] != 1):
        raise ValueError('not a unique primary movie')
    roots = [(Path(p), lib) for p, lib in db.execute('SELECT path,library_id FROM library_roots')
             if Path(p) in Path(folder).parents]
    if not roots or Path(folder) not in Path(path).parents:
        raise ValueError('unowned file')
    root = max((p for p, _ in roots), key=lambda p: len(p.parts))
    if [lib for p, lib in roots if p == root] != [owner]:
        raise ValueError('ambiguous library')
    return dict(fileId=key, folder=folder, facet=facet, root=str(root), size=size,
                season=season, number=number, tvdb=tvdb, tmdb=tmdb,
                scope=dict(libraryId=owner, titleId=title, episodeId=episode))


def jellyfin_target(db, jellyfin, item):
    row = jellyfin.execute('''SELECT Path,Type,ParentIndexNumber,IndexNumber
                              FROM BaseItems WHERE Id=?''', (item,)).fetchone()
    if not row:
        raise ValueError('unknown Jellyfin item')
    path, kind, season, number = row
    if jellyfin.execute('SELECT count(*) FROM BaseItems WHERE Path=?', (path,)).fetchone()[0] != 1:
        raise ValueError('ambiguous Jellyfin path')
    file = Path(path)
    if file.resolve(strict=True) != file or not file.is_file():
        raise ValueError('stale or aliased file')
    binding = file_binding(db, path)
    if binding['scope']['episodeId']:
        if (kind != 'MediaBrowser.Controller.Entities.TV.Episode' or
                str(season) != str(binding['season']) or str(number) != str(binding['number'])):
            raise ValueError('Jellyfin episode numbering mismatch')
        ids = list(jellyfin.execute('''SELECT lower(ProviderId),ProviderValue FROM BaseItemProviders
            WHERE ItemId=? AND lower(ProviderId) IN ('tvdb','tmdb')''', (item,)))
        if not ids or any(not value or str(value) != str(binding[key]) for key, value in ids):
            raise ValueError('unconfirmed provider identity')
    elif kind != 'MediaBrowser.Controller.Entities.Movies.Movie':
        raise ValueError('not a Jellyfin movie')
    stat = file.stat()
    if stat.st_nlink != 1 or stat.st_size != binding['size']:
        raise ValueError('shared or changed file')
    return dict(item=item, path=path, binding=binding, device=stat.st_dev, inode=stat.st_ino,
                modified=stat.st_mtime_ns)


def jellyfin_event(root, db, jellyfin, api, action, item, event, *, original_fd=None):
    from uuid import UUID
    item, event = (str(UUID(value)).upper() for value in (item, event))
    receipt = root / ('jellyfin-' + event + '.json')
    if action == 'begin':
        if receipt.exists():
            raise ValueError('duplicate operation')
        target = jellyfin_target(db, jellyfin, item)
        publish(receipt, dict(target=target, history=history_snapshot(jellyfin, item)))
        action = 'intent'
    else:
        target = json.loads(receipt.read_text())['target']
        if target['item'] != item:
            raise ValueError('event identity changed')
        if action == 'failure':
            if jellyfin_target(db, jellyfin, item) != target:
                raise ValueError('ambiguous failure')
        elif action == 'success':
            # Missing paths cannot distinguish unlink from a move. Only the
            # original descriptor, pinned across the operation, can prove it.
            if original_fd is None or file_binding(db, target['path']) != target['binding']:
                raise ValueError('unverified original or changed binding')
            stat = os.fstat(original_fd)
            if (stat.st_nlink or stat.st_dev != target['device'] or stat.st_ino != target['inode']
                    or stat.st_mtime_ns != target['modified'] or stat.st_size != target['binding']['size']):
                raise ValueError('original file not removed unchanged')
            if (Path(target['binding']['root']).stat().st_dev != target['device']
                    or jellyfin.execute('SELECT 1 FROM BaseItems WHERE Id=? OR Path=?',
                                        (item, target['path'])).fetchone()):
                raise ValueError('unconfirmed removal')
            try:
                Path(target['path']).lstat()
            except FileNotFoundError:
                pass
            else:
                raise ValueError('payload still present')
        else:
            raise ValueError('invalid action')
    deletion(root, db, api, action, dict(target['binding']['scope'], eventId=event))


# Check-only. No listener or production CLI calls this protocol.
def require_idle(db, scope):
    # A season pack may be tracked against any episode. Block the entire title,
    # unscoped work and all nonterminal imports (including unknown states).
    busy, = db.execute('''SELECT
        EXISTS(SELECT 1 FROM download_submissions WHERE (title_id=:title OR title_id IS NULL)
            AND coalesce(tracked_state,'') NOT IN ('failed','imported')) OR
        EXISTS(SELECT 1 FROM pending_releases WHERE (title_id=:title OR title_id IS NULL)
            AND coalesce(status,'') NOT IN ('dismissed','expired','rejected')) OR
        EXISTS(SELECT 1 FROM workflow_operations WHERE (title_id=:title OR title_id IS NULL)
            AND coalesce(status,'') NOT IN ('completed','failed','cancelled')) OR
        EXISTS(SELECT 1 FROM imports WHERE coalesce(status,'') NOT IN ('completed','failed'))''',
        {'title': scope['titleId']}).fetchone()
    if busy:
        raise ValueError('outstanding or ambiguous work')


def parent_scope(db, scope):
    # setEpisodeMonitored(true) also enables an unmonitored collection/title.
    row = db.execute('''SELECT e.collection_id,t.monitored,c.monitored FROM episodes e
        JOIN titles t ON t.id=e.title_id
        JOIN collections c ON c.id=e.collection_id AND c.title_id=t.id
        WHERE e.id=? AND t.id=? AND t.library_id=? AND t.deleted_at IS NULL''',
        (scope['episodeId'], scope['titleId'], scope['libraryId'])).fetchone()
    if not row or row[1:] != (1, 1):
        raise ValueError('unsafe parent scope')
    return row[0]


def verify_session(db, jellyfin, record):
    require_idle(db, record["scope"])
    target = record['target']
    if (jellyfin_target(db, jellyfin, target['item']) != target or
            parent_scope(db, record['scope']) != record['collection']):
        raise ValueError('episode identity changed')


def set_monitor(root, db, jellyfin, api, record, desired):
    scope = record['scope']
    with (root / 'deletion.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        events = json.loads((root / 'deletion-events.json').read_text())
        if events.get(scope['eventId']) != ['intent', scope]:
            raise ValueError('hold changed')
        verify_session(db, jellyfin, record)
        if monitored(db, scope) != desired:
            value = dict(episodeId=scope['episodeId'], monitored=desired)
            result = api.mutate('setEpisodeMonitored', 'SetEpisodeMonitoredInput', value, 'id monitored')
            if result != dict(id=scope['episodeId'], monitored=desired):
                raise ValueError('unexpected mutation result')
        verify_session(db, jellyfin, record)
        if monitored(db, scope) != desired:
            raise ValueError('monitor change not committed')


def episode_session(root, db, jellyfin, api, actor, item, event):
    """One authorized caller, one preview and one pinned inode until the result."""
    from uuid import UUID, uuid4
    actor, item, event = (str(UUID(value)).upper() for value in (actor, item, event))
    if not all(UUID(value).int for value in (actor, item, event)):
        raise ValueError('empty identity')
    receipt = root / ('session-' + event + '.json')
    with (root / 'session.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        target = jellyfin_target(db, jellyfin, item)
        scope = dict(target['binding']['scope'], eventId=event)
        require_idle(db, scope)
        if not scope['episodeId'] or receipt.exists():
            raise ValueError('not a fresh single episode request')
        reconcile_holds(root)
        holds = root / 'deletion-holds.json'
        if holds.exists() and any(row['titleId'] == scope['titleId'] and
                                  row['episodeId'] in (None, scope['episodeId'])
                                  for row in json.loads(holds.read_text())):
            raise ValueError('existing hold')
        record = dict(target=target, scope=scope, actor=actor, collection=parent_scope(db, scope),
                      original=bool(monitored(db, scope)), phase='preparing')
        with open(target['path'], 'rb', opener=lambda p, flags: os.open(p, flags | os.O_NOFOLLOW)) as pinned:
            stat = os.fstat(pinned.fileno())
            if (stat.st_dev, stat.st_ino) != (target['device'], target['inode']):
                raise ValueError('wrong descriptor')
            token = str(uuid4())
            response = yield dict(scope, token=token, path=target['path'], files=1, actor=actor, item=item)
            if response != token or monitored(db, scope) != record['original']:
                raise ValueError('stale preview')
            verify_session(db, jellyfin, record)
            publish(receipt, record)
            jellyfin_event(root, db, jellyfin, api, "begin", item, event)
            set_monitor(root, db, jellyfin, api, record, False)
            # Persist the uncertainty before sending permission. On disconnect or
            # crash no worker can safely infer the result from a missing path.
            record['phase'] = 'awaiting-result'
            publish(receipt, record)
            outcome = yield 'ready'
            require_idle(db, scope)
            if outcome == 'failure':
                verify_session(db, jellyfin, record)
                record['phase'] = 'restoring'
                publish(receipt, record)
                set_monitor(root, db, jellyfin, api, record, record['original'])
            elif outcome != 'success' or monitored(db, scope):
                raise ValueError('unconfirmed or suspension lost')
            jellyfin_event(root, db, jellyfin, api, outcome, item, event, original_fd=pinned.fileno())
            record['phase'] = outcome
            publish(receipt, record)
        yield 'ok'


def recover_sessions(root, db, jellyfin, api, now):
    """Retry verified refusals only. A lost controller response is never replayed."""
    alerts = {}
    with (root / 'session.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        reconcile_holds(root)
        for receipt in root.glob('session-*.json'):
            record = json.loads(receipt.read_text())
            phase = record['phase']
            if phase in ('success', 'failure'):
                continue
            scope = record['scope']
            event = scope['eventId']
            delays = (30, 120, 300, 900, 1800)
            attempts = record.get('attempts', 0)
            if phase != 'restoring' or attempts >= len(delays):
                alerts[event] = 'review'
                continue
            if record.get('due', 0) > now:
                alerts[event] = 'retry'
                continue
            # Charge a retry before the mutation. On restart always read back
            # first, including after losing the response to a successful write.
            record.update(attempts=attempts + 1, due=now + delays[attempts])
            publish(receipt, record)
            try:
                set_monitor(root, db, jellyfin, api, record, record['original'])
                jellyfin_event(root, db, jellyfin, api, 'failure', record['target']['item'], event)
            except (ValueError, OSError, sqlite3.Error):
                alerts[event] = 'review' if attempts + 1 == len(delays) else 'retry'
                continue
            record['phase'] = 'failure'
            publish(receipt, record)
        publish(root / 'custody-alerts.json', alerts)
    return alerts


def serve_episode(client, root, db, jellyfin, api):
    """Check-only transport: the server holds the descriptor across both messages."""
    from contextlib import closing
    client.settimeout(35)
    with client.makefile('rb') as reader:
        def receive():
            line = reader.readline(160)
            if not line.endswith(b'\n'):
                raise ValueError('incomplete custody message')
            return line[:-1].decode('ascii')
        actor, item, event = receive().split()
        with closing(episode_session(root, db, jellyfin, api, actor, item, event)) as session:
            client.sendall((json.dumps(next(session)) + '\n').encode())
            for _ in range(2):
                client.sendall((session.send(receive()) + '\n').encode())


if __name__ == '__main__':
    if os.geteuid() != 0:
        raise PermissionError('root required')
    os.umask(0o077)
    db = database('scryer/scryer')
    _, common, action = sys.argv
    if action == "jellyfin":
        raise SystemExit("Jellyfin deletion interception disabled: no native pre-delete suspension")
    if action == 'audit':
        json.dump(report(db, database('jellyfin/data/jellyfin')), sys.stdout)
    else:
        deletion(ROOT, db, runpy.run_path(common)['Scryer'].saved(), action, json.load(sys.stdin))
