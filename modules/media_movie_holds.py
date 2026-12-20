"""Read-only Scryer check, independent of the changing MISSING result.

Atomically install ROOT/movie-holds.json (worker-owned, 0600): a nonempty
array of exact FIELDS records from independently reviewed history. Use native
text timestamps, episodeId=null, submissionId=download_submissions.id and
importEventId=domain_events.event_id. Only monitored, standalone movies.
Registration is permanent, even if the first native check fails. No release
protocol. Back up the file and movie-holds.db together; loss of both looks
like a fresh install. This samples native rows, not disk or client queues.
"""
import json
import os
import sqlite3
import stat
from contextlib import closing
from datetime import datetime


KEYS = ('titleId', 'wantedId', 'submissionId', 'importEventId')
DATES = ('createdAt', 'submittedAt', 'occurredAt')
FIELDS = {*KEYS, *DATES, 'libraryId', 'episodeId'}


def unique_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError('duplicate field')
    return obj


def load(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'r', encoding='utf8') as source:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077):
            raise ValueError('not private')
        holds = json.load(source, object_pairs_hook=unique_object)
    if not isinstance(holds, list) or not holds:
        raise ValueError('expected holds')
    for h in holds:
        if (not isinstance(h, dict) or h.keys() != FIELDS or h['episodeId'] is not None
                or not all(isinstance(h[k], str) and h[k] and h[k] == h[k].strip()
                           for k in FIELDS - {'episodeId'})):
            raise ValueError('invalid movie identity')
        for key in DATES:
            if datetime.fromisoformat(h[key]).tzinfo is None:
                raise ValueError('ambiguous timestamp')
    for key in KEYS:
        if len({h[key] for h in holds}) != len(holds):
            raise ValueError('overlapping registrations')
    return holds


def registered(root):
    ledger = root / 'movie-holds.db'
    try:
        info = ledger.lstat()
    except FileNotFoundError:
        initial = True
    else:
        initial = False
        if not stat.S_ISREG(info.st_mode):
            raise ValueError('invalid ledger')
    try:
        holds = load(root / 'movie-holds.json')
    except FileNotFoundError:
        if initial:
            return []
        raise
    records = {json.dumps(h, sort_keys=True) for h in holds}
    with closing(sqlite3.connect(ledger, timeout=3)) as db, db:
        db.execute('BEGIN IMMEDIATE')
        if initial:
            db.execute('CREATE TABLE registrations(identity TEXT PRIMARY KEY NOT NULL, registered_at INTEGER NOT NULL)')
        previous = {row[0] for row in db.execute('SELECT identity FROM registrations')}
        if not previous <= records or (not initial and not previous):
            raise ValueError('registration lost or changed')
        db.executemany('INSERT INTO registrations VALUES (?,unixepoch())',
                       [(r,) for r in records - previous])
    return holds


def verify_workflows(db, h, *, verified_paused=False):
    """Strict idle preflight by default. Only the passive check has verified a pause."""
    # JobRunStatus::Warning is terminal. Require a finish stamp for warnings.
    # A scheduler trigger alone does not exclude acquisition or import work.
    work = db.execute('''SELECT title_id,status,job_key,operation_type,trigger_source,
            collection_id IS NULL AND episode_id IS NULL AND series_movie_link_id IS NULL
            AND release_id IS NULL AND media_file_id IS NULL AND completed_at IS NULL
        FROM workflow_operations WHERE (title_id=:titleId OR coalesce(trim(title_id),'')='')
        AND coalesce(status,'') NOT IN ('completed','failed','cancelled')
        AND NOT (status IS 'warning' AND julianday(completed_at) IS NOT NULL)''', h)
    for title, status, key, operation, trigger, unscoped in work:
        if (title is not None or status not in ('queued', 'running', 'discovering')
                or trigger not in ('scheduled_startup', 'scheduled_interval', 'scheduled_daily')):
            raise ValueError('unresolved workflow')
        # The movie-offers control matches RSS without grabbing a paused movie.
        # Keep inspecting sibling rows; queued or scoped work is not exempt.
        if (verified_paused and unscoped and status == 'running' and trigger == 'scheduled_interval'
                and key == operation == 'rss_sync'):
            continue
        if key == operation and key in ('prowlarr_sync', 'health_checks', 'plugin_registry_refresh', 'auto_backup'):
            continue
        if key in ('background_library_refresh_series', 'background_library_refresh_anime',
                   'library_scan_series', 'library_scan_anime') and (
                operation == key or (operation.startswith(key + ':') and operation[len(key)+1:].strip())):
            continue
        raise ValueError('possible movie workflow')


def identifier(value):
    return isinstance(value, str) and value and value == value.strip()


def import_orphan(db, held, row):
    status, kind, client, system, download, canonical, raw = row
    if (kind not in ('movie_download', 'series_download', 'manual_import')
            or status not in ('pending', 'running', 'processing', 'queued')
            or not all(map(identifier, (client, system, download)))
            or (canonical is not None and not identifier(canonical))):
        raise ValueError('unknown import')
    # Client download IDs and canonical submission IDs are different namespaces.
    # Do not let stale persisted evidence override a current binding.
    matches = db.execute('''SELECT id,title_id,download_client_id,download_client_type,download_id
        FROM download_submissions WHERE id=? OR
        (download_client_id=? AND download_id=?) LIMIT 2''',
        (canonical, client, download)).fetchall()
    payload = json.loads(raw, object_pairs_hook=unique_object)
    completed = payload.get('completed', {})
    if any(completed.get(k, v) != v for k, v in (
            ('client_id', client), ('client_type', system), ('download_id', download))):
        raise ValueError('conflicting client identity')
    targets = {payload[k] for k in ('title_id', 'target_title_id', 'manual_title_id')
               if payload.get(k) is not None}
    evidence = payload.get('release_evidence')
    submission = None
    if evidence is not None:
        if evidence.keys() == {'ScryerSubmission'}:
            submission = evidence['ScryerSubmission']
            targets.add(submission['title_id'])
        elif evidence.keys() != {'DownloaderObservation'}:
            raise ValueError('unknown release evidence')
    if matches:
        [(key, title, source, client_type, token)] = matches
        if ((source, client_type, token) != (client, system, download)
                or canonical not in (None, key) or not identifier(title) or title in held
                or targets - {title}):
            raise ValueError('conflicting import identity')
        if db.execute('SELECT 1 FROM titles WHERE id=? AND deleted_at IS NULL',
                      (title,)).fetchall() != [(1,)]:
            raise ValueError('missing import owner')
        return False

    # Only the exact persisted series episode form can distinguish a lost
    # submission from a wholly unassigned import. Never infer scope from age.
    if kind != 'series_download' or not submission or submission['facet'] != 'series':
        raise ValueError('unassigned import')
    title = submission['title_id']
    scope = submission['scope']
    episode = scope['Episode']['episode_id']
    if (not identifier(title) or title in held or targets != {title} or not identifier(episode)
            or scope != {'Episode': {'episode_id': episode}}):
        raise ValueError('ambiguous episode evidence')
    owners = db.execute('SELECT facet,deleted_at FROM titles WHERE id=?', (title,)).fetchall()
    episodes = db.execute('SELECT title_id FROM episodes WHERE id=?', (episode,)).fetchall()
    if (episodes and episodes != [(title,)]) or (owners and owners[0][0] != 'series'):
        raise ValueError('conflicting episode owner')
    return owners != [('series', None)] or not episodes


def verify_imports(db, holds, bad):
    held = {h['titleId'] for h in holds}
    rows = db.execute('''SELECT status,import_type,source_client_id,source_system,
            download_id,canonical_download_id,payload_json FROM imports
        WHERE coalesce(status,'') NOT IN ('completed','failed','skipped')''')
    uncertain = False
    for row in rows:
        try:
            orphan = import_orphan(db, held, row)
        except (ValueError, TypeError, KeyError, AttributeError):
            uncertain = True
            continue
        if orphan:
            bad['orphan-imports'] = ('Unresolved historical episode import. Review native ownership; '
                                     'no cleanup authorized.')
    if uncertain:
        raise ValueError('unresolved imports')


def verify(db, h):
    # Compare whole sets, not just matching rows. Replacement, duplicate or
    # malformed sibling claims must not disappear behind a join or state filter.
    wanted = db.execute('''SELECT id,title_id,created_at,status,media_type,episode_id,
            collection_id,series_movie_link_id,grabbed_release FROM wanted_items
        WHERE title_id=:titleId OR id=:wantedId LIMIT 2''', h).fetchall()
    if wanted != [(h['wantedId'], h['titleId'], h['createdAt'], 'paused', 'movie',
                   None, None, None, None)]:
        raise ValueError('wanted drift')
    submissions = db.execute('''SELECT id,title_id,submitted_at,tracked_state,facet,
            episode_id,collection_id,series_movie_link_id FROM download_submissions
        WHERE title_id=:titleId OR id=:submissionId OR title_id IS NULL LIMIT 2''', h).fetchall()
    if submissions != [(h['submissionId'], h['titleId'], h['submittedAt'], 'imported',
                        'movie', None, None, None)]:
        raise ValueError('submission drift')
    # imports.download_id is a client token, not download_submissions.id.
    history = db.execute('''SELECT i.status,i.canonical_download_id FROM download_submissions d
        JOIN imports i ON i.download_id=d.download_id AND i.source_client_id=d.download_client_id
                       AND i.source_system=d.download_client_type
        WHERE d.id=:submissionId AND trim(d.download_id)<>'' AND trim(d.download_client_id)<>''
        LIMIT 2''', h).fetchall()
    if history not in ([('completed', None)], [('completed', h['submissionId'])]):
        raise ValueError('ambiguous historical import')
    events = db.execute('''SELECT event_id,title_id,occurred_at,facet FROM domain_events
        WHERE title_id=:titleId AND event_type='import_completed' LIMIT 2''', h).fetchall()
    if events != [(h['importEventId'], h['titleId'], h['occurredAt'], 'movie')]:
        raise ValueError('import drift')
    owner = db.execute('''SELECT t.library_id,t.monitored FROM titles t
        JOIN libraries l ON l.id=t.library_id AND l.facet=t.facet
        WHERE t.id=:titleId AND t.deleted_at IS NULL AND t.facet='movie' ''', h).fetchall()
    if owner != [(h['libraryId'], 1)]:
        raise ValueError('owner drift')
    # Reject every pending role (including standby/fallback), even old rows.
    busy, = db.execute('''SELECT
        EXISTS(SELECT 1 FROM pending_releases WHERE title_id=:titleId
               OR wanted_item_id=:wantedId OR title_id IS NULL) OR
        EXISTS(SELECT 1 FROM download_submission_episode_links WHERE download_id=:submissionId) OR
        EXISTS(SELECT 1 FROM media_files WHERE title_id=:titleId) OR
        EXISTS(SELECT 1 FROM title_external_ids x JOIN title_external_ids y
               ON x.source=y.source AND x.external_id=y.external_id
               JOIN titles other ON other.id=y.title_id
               WHERE x.title_id=:titleId AND x.source IN ('tvdb','imdb','tmdb')
               AND other.id<>:titleId AND other.facet='movie' AND other.deleted_at IS NULL)
        ''', h).fetchone()
    if busy:
        raise ValueError('overlapping work or ownership')


def check(root, uri, bad):
    try:
        holds = registered(root)
        if holds:
            with closing(sqlite3.connect(uri, uri=True, timeout=3)) as db:
                db.execute('PRAGMA query_only=ON')
                db.execute('BEGIN')
                verify_imports(db, holds, bad)
                for hold in holds:
                    verify(db, hold)
                    verify_workflows(db, hold, verified_paused=True)
    except Exception as error:
        bad['movie-holds'] = (f'Cannot confirm historical movie holds ({type(error).__name__}). '
                              'Review private registrations and native work. Do not resume automatically.')
