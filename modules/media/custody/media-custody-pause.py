"""Check-only, one-shot pause of an already held episode. Never grants deletion."""
import fcntl
import json
import runpy
import sqlite3
from pathlib import Path
from uuid import UUID

custody = runpy.run_path(str(Path(__file__).with_name('media-custody.py')))


def native(db, scope, status):
    # Count claims before filtering by owner or status. A broken second claim
    # must not disappear in a join. A title/season row may cover this episode.
    # fd1ed3d6: even standby on a sibling can submit a season pack. In
    # addition to require_idle's title check, follow the wanted anchor.
    if db.execute('''SELECT 1 FROM wanted_items w WHERE w.title_id=:titleId AND (
            coalesce(w.status,'') NOT IN ('completed','paused','wanted') OR
            w.grabbed_release IS NOT NULL OR EXISTS (
                SELECT 1 FROM pending_releases p WHERE p.wanted_item_id=w.id
                AND coalesce(p.status,'') NOT IN ('dismissed','expired','rejected')))
            LIMIT 1''', scope).fetchone():
        raise ValueError('active or retained work on title')
    rows = db.execute('''SELECT id,title_id,episode_id,media_type,collection_id,
            series_movie_link_id,status,created_at,updated_at,last_search_at
        FROM wanted_items WHERE episode_id=:episodeId
            OR (title_id=:titleId AND episode_id IS NULL) LIMIT 2''', scope).fetchall()
    if len(rows) != 1:
        raise ValueError('missing or competing wanted scope')
    key, title, episode, media, parent, link, state, created, updated, searched = rows[0]
    if (not isinstance(key, str) or not key.strip() or key != key.strip()
            or (title, episode, media, link, state) != (
                scope['titleId'], scope['episodeId'], 'episode', None, status)
            or not created or not updated):
        raise ValueError('not an exact native ' + status + ' episode')
    owners = db.execute('''SELECT c.id,t.facet FROM titles t
        JOIN libraries l ON l.id=t.library_id AND l.facet=t.facet
        JOIN episodes e ON e.title_id=t.id
        JOIN collections c ON c.id=e.collection_id AND c.title_id=t.id
        WHERE t.id=:titleId AND t.library_id=:libraryId AND e.id=:episodeId
          AND t.deleted_at IS NULL AND t.monitored=1 AND e.monitored=1 AND c.monitored=1
          AND t.facet IN ('series','anime')''', scope).fetchall()
    if len(owners) != 1 or not owners[0][0] or parent not in (None, owners[0][0]):
        raise ValueError('wrong episode owner or collection')
    if db.execute('SELECT count(*) FROM wanted_items WHERE id=?', (key,)).fetchone()[0] != 1:
        raise ValueError('ambiguous mutation key')
    return dict(id=key, collection=owners[0][0], parent=parent, created=created,
                updated=updated, searched=searched)


def inspect_claim(root, db, jellyfin, event, status='completed'):
    """Snapshot for a trusted caller's preview, not an authentication token."""
    if not UUID(event).int or str(UUID(event)).upper() != event:
        raise ValueError('invalid event')
    target = json.loads((root / f'jellyfin-{event}.json').read_text())['target']
    scope = dict(target['binding']['scope'], eventId=event)
    if not all(isinstance(value, str) and value.strip() for value in scope.values()):
        raise ValueError('incomplete scope')
    events = json.loads((root / 'deletion-events.json').read_text())
    holds = json.loads((root / 'deletion-holds.json').read_text())
    active = [row for key, (phase, row) in events.items() if phase not in ('failure', 'request')]
    if (events.get(event) != ['intent', scope] or holds != active or
            [row for row in active if row['titleId'] == scope['titleId'] or
             row['episodeId'] == scope['episodeId']] != [scope]):
        raise ValueError('stale or conflicting hold')
    if db.in_transaction or jellyfin.in_transaction:
        raise ValueError('need fresh committed reads')
    wanted = native(db, scope, status)
    claim = dict(scope=scope, target=target, wanted=wanted, collection=wanted['collection'])
    custody['verify_session'](db, jellyfin, claim)
    return claim


def pause(root, db, jellyfin, post, preview):
    """post receives GraphQL text and returns the full decoded response, without retries."""
    event = preview['scope']['eventId']
    path = root / 'episode-pauses.json'
    with (root / 'deletion.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        claim = inspect_claim(root, db, jellyfin, event)
        if claim != preview:
            raise ValueError('stale preview')
        key = claim['wanted']['id']
        try:
            journal = json.loads(path.read_text())
        except FileNotFoundError:
            journal = {}
        for previous, entry in journal.items():
            if (previous == event or entry['scope']['titleId'] == claim['scope']['titleId']
                    or entry['scope']['episodeId'] == claim['scope']['episodeId']
                    or entry['wanted']['id'] == key):
                raise ValueError('previous pause requires review')
        # Even a crash before send consumes this claim. Never infer permission
        # to retry or restore from either the journal or current native status.
        journal[event] = dict(claim, phase='uncertain', alert='review required')
        custody['publish'](path, journal)
        if inspect_claim(root, db, jellyfin, event) != claim:
            raise ValueError('claim changed before pause')
        result = post('mutation{pauseWantedItem(id:' + json.dumps(key) + '){id}}')
        if result != {'data': {'pauseWantedItem': {'id': key}}}:
            raise ValueError('uncertain pause response')
        after = inspect_claim(root, db, jellyfin, event, 'paused')
        expected = dict(claim, wanted=dict(claim['wanted'], updated=after['wanted']['updated']))
        if after != expected:
            raise ValueError('pause identity changed')
        journal[event].update(phase='paused', committed=after['wanted'], alert=None)
        custody['publish'](path, journal)


def review(root, db, jellyfin):
    """Explicit check after restart or later changes. Alerts are sticky, never repairs."""
    path = root / 'episode-pauses.json'
    with (root / 'deletion.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        journal = json.loads(path.read_text())
        for event, entry in journal.items():
            if entry['alert']:
                continue
            try:
                current = inspect_claim(root, db, jellyfin, event, 'paused')
                if (entry['phase'] != 'paused' or current['wanted'] != entry['committed'] or
                        any(current[k] != entry[k] for k in ('scope', 'target', 'collection'))):
                    raise ValueError('paused claim changed')
            except (ValueError, OSError, sqlite3.Error, KeyError, TypeError):
                entry['alert'] = 'overlap or lost pause evidence; review required'
                custody['publish'](path, journal)
        return {event: entry['alert'] for event, entry in journal.items() if entry['alert']}
