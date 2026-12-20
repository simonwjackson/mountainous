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
    # Unscoped workflows and imports cannot safely be attributed elsewhere.
    busy, = db.execute('''SELECT
        EXISTS(SELECT 1 FROM pending_releases WHERE title_id=:titleId
               OR wanted_item_id=:wantedId OR title_id IS NULL) OR
        EXISTS(SELECT 1 FROM download_submission_episode_links WHERE download_id=:submissionId) OR
        EXISTS(SELECT 1 FROM media_files WHERE title_id=:titleId) OR
        EXISTS(SELECT 1 FROM workflow_operations WHERE (title_id=:titleId OR title_id IS NULL)
               AND coalesce(status,'') NOT IN ('completed','failed','cancelled')) OR
        EXISTS(SELECT 1 FROM imports WHERE coalesce(status,'') NOT IN ('completed','failed')) OR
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
                for hold in holds:
                    verify(db, hold)
    except Exception as error:
        bad['movie-holds'] = (f'Cannot confirm historical movie holds ({type(error).__name__}). '
                              'Review private registrations and native work. Do not resume automatically.')
