"""Watch the live acquisition path. Only Scryer may select and submit releases."""

import json
import fcntl
import media_acquisition
import media_movie_holds
from refresh_run import STATUS_SQL
from media_acquisition import proof_complete, unavailable
import os
import re
import runpy
import shutil
import sqlite3
import subprocess
import sys
import time
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from urllib.error import HTTPError

ROOT = Path('/var/lib/media-pipeline')
SCRYER_DB = 'file:/var/lib/scryer/scryer.db?mode=ro'
LEGACY_STAGING = Path('/srv/basin/downloads/usenet/completed')
HOUR = 3600
INDEXERS = ('NZBGeek', 'altHUB', 'NinjaCentral')
MISSING = '''query($offset:Int!){wantedItems(wantedKind:MISSING,limit:100,offset:$offset){
  totalCount hasMore items{id titleId episodeId seasonNumber libraryId status lastSearchAt
  latestReleaseDecision{decisionCode releaseTitle createdAt}}}}'''


def epoch(value):
    return datetime.fromisoformat(value).timestamp() if value else 0


def missing(api):
    rows = []
    total = None
    while True:
        page = api.graphql(MISSING, {'offset': len(rows)})['wantedItems']
        if total is None:
            total = page['totalCount']
        items = page['items']
        if (type(page['totalCount']) is not int or page['totalCount'] != total
                or not isinstance(items, list) or len(rows) + len(items) > total):
            raise ValueError('inconsistent wanted count')
        for row in items:
            if not all(isinstance(row[k], str) and row[k].strip()
                       for k in ('id', 'titleId', 'libraryId', 'status')):
                raise ValueError('incomplete wanted item')
            for key in ('episodeId', 'seasonNumber', 'lastSearchAt'):
                if row[key] is not None and not (isinstance(row[key], str) and row[key].strip()):
                    raise ValueError('invalid wanted scope or search date')
            epoch(row['lastSearchAt'])  # Validate the snapshot even though this isn't search evidence.
            decision = row['latestReleaseDecision']
            if decision is not None and not all(isinstance(decision[k], str) and decision[k]
                                                for k in ('decisionCode', 'releaseTitle', 'createdAt')):
                raise ValueError('incomplete release decision')
        rows.extend(items)
        if page['hasMore'] is False:
            if len(rows) != total or len({r['id'] for r in rows}) != total:
                raise ValueError('inconsistent wanted snapshot')
            return rows
        if page['hasMore'] is not True or not items or len(rows) == total:
            raise ValueError('invalid continuation')


def due(rows, attempts, now):
    # Reserve six hours for the walk. Keep seasons within one library and avoid
    # starving later scopes when a search returns no new lastSearchAt.
    for r in sorted(rows, key=lambda x: epoch(x['lastSearchAt'])):
        if r['status'] != 'WANTED' or now - epoch(r['lastSearchAt']) < 18 * HOUR:
            continue
        if not r['libraryId'] or not r['titleId']:
            continue
        target = dict(wantedKind='MISSING', libraryIds=[r['libraryId']], titleId=r['titleId'])
        if r['seasonNumber'] is not None:
            target['seasonNumber'] = int(r['seasonNumber'])
        elif r['episodeId']:
            target['wantedItemId'] = r['id']
        key = json.dumps(target, sort_keys=True)
        if now - attempts.get(key, 0) >= 18 * HOUR:
            return key, target
    return None


def save(path, data):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, sort_keys=True))
    tmp.replace(path)


def read(path):
    return json.loads(path.read_text()) if path.exists() else {}


def query(db, sql, args=()):
    name = db if '/' in db else f'{db}/{db}'
    with sqlite3.connect(f'file:/var/lib/{name}.db?mode=ro', uri=True, timeout=3) as c:
        return c.execute(sql, args).fetchall()


def command(*args):
    return subprocess.check_output(args, text=True, timeout=5).strip()


def isolation():
    ns = Path('/run/netns/vpn')
    if ns.samefile('/proc/1/ns/net'):
        return False
    for unit in ('nzbfast', 'transmission', 'prowlarr'):
        pid = int(command('systemctl', 'show', '-p', 'MainPID', '--value', unit))
        if not pid or not ns.samefile(f'/proc/{pid}/ns/net'):
            return False
    routes = json.loads(command('ip', '-n', 'vpn', '-j', 'route', 'show', 'default'))
    return bool(routes) and all(route.get('dev') == 'wg-vpn' for route in routes)


def infrastructure(bad, now):
    for unit in ('media-vpn', 'nzbfast', 'transmission', 'prowlarr', 'scryer', 'jellyfin',
                 'media-library-mover-nightly.timer', 'media-library-mover-low-space.timer'):
        if command('systemctl', 'show', '--value', '-p', 'ActiveState', unit) != 'active':
            bad[unit] = f'Restore {unit} and check its journal.'
    if 'media-vpn' in bad or not isolation():
        bad['isolation'] = 'Stop download clients. Restore the vpn namespace and wg-vpn route.'
    for name in INDEXERS:
        # Prowlarr performs the real network transaction in vpn. Never retry
        # an indexer URL via the host network when the namespace is broken.
        # A connection failure may update only IndexerStatus. Expiring the
        # retry delay does not prove the next connection succeeded.
        # Ignore unrelated successes, but retain every failure. A tie is not recovery.
        recent = query('prowlarr', f'''SELECT h.Successful, unixepoch(h.Date),
                s.MostRecentFailure IS NULL OR julianday(h.Date)>julianday(s.MostRecentFailure),
                s.DisabledTill IS NULL OR unixepoch(s.DisabledTill)<=?
            FROM History h JOIN Indexers i ON h.IndexerId=i.Id
            LEFT JOIN IndexerStatus s ON s.ProviderId=i.Id
            WHERE i.Name=? AND unixepoch(h.Date)>?
                AND (h.Successful=0 OR ({media_acquisition.UNCACHED_SEARCH}))
            ORDER BY julianday(h.Date) DESC,h.Successful ASC LIMIT 1''', (now, name, now - 540))
        if not recent or not all(recent[0]) or recent[0][1] > now:
            bad[name] = 'Check Prowlarr failure status, history, quota and VPN.'
    for path in ('/srv', '/srv/range/media/tv', '/srv/range/media/movies'):
        if shutil.disk_usage(path).free < 1024**3 or not os.access(path, os.W_OK):
            bad[path] = 'Import path unavailable. Restore space or mount; do not delete media.'


def classify(rows, submissions, now, evidence=None):
    groups = {'search': [], 'decision': [], 'grab': [], 'failed': [], 'inventory': []}
    for r in rows:
        # A restore can advance lastSearchAt without contacting a single provider.
        if evidence is None or not proof_complete(evidence.get(r['id'], {}), now):
            groups['search'].append(r)
        if r['status'] == 'COMPLETED':
            groups['inventory'].append(r)
        d = r['latestReleaseDecision']
        if not d:
            groups['decision'].append(r)
        elif d['decisionCode'] == 'eligible' and now - epoch(d['createdAt']) >= 300:
            state = submissions.get((r['titleId'], d['releaseTitle'].lower()))
            if not state:
                groups['grab'].append(r)
            elif state == 'failed':
                groups['failed'].append(r)
    return groups


def backlog(api, bad, now):
    rows = missing(api)
    submissions = {(title, release.lower()): state for title, release, state in query(
        'scryer', 'SELECT title_id, source_title, tracked_state FROM download_submissions '
        'WHERE source_title IS NOT NULL ORDER BY submitted_at')}
    evidence = read(ROOT / 'evidence.json')
    if not isinstance(evidence, dict):
        raise ValueError('invalid search evidence')
    groups = classify(rows, submissions, now, evidence)
    actions = dict(search='Observer search coverage unverified for the last 24h. '
                          'Check evidence.json and native-coverage.json separately.',
                   decision='Check empty results and routing in Scryer.',
                   grab='Inspect eligibility and pending delays before retrying.',
                   failed='Check failed submissions and blocklist; find another release.',
                   inventory='Compare completed records with library files and Jellyfin.')
    for key, items in groups.items():
        if items:
            bad[key] = f"{len(items)} affected; example {items[0]['id']}. {actions[key]}"
    return rows


def routing_plan(raw):
    # System settings can store the object directly or as a JSON string.
    if raw is None or raw.strip() in ('', '__inherit__'):
        return {}
    plan = json.loads(raw)
    if isinstance(plan, str):
        plan = json.loads(plan) if plan.strip() not in ('', '__inherit__') else {}
    if plan is None:
        return {}
    if not isinstance(plan, dict):
        raise ValueError('invalid indexer routing')
    return plan


def library_routing(db, automatic):
    # Settings store uses exact scope IDs, not an unscoped system override.
    rows = db.execute('''SELECT l.id,l.name,l.facet,
            COALESCE(v.value_json,d.default_value_json), COALESCE(f.value_json,d.default_value_json)
        FROM libraries l JOIN settings_definitions d ON d.scope='system' AND d.key_name='indexer.routing'
        LEFT JOIN settings_values v ON v.setting_definition_id=d.id AND v.scope=d.scope AND v.scope_id=l.id
        LEFT JOIN settings_values f ON f.setting_definition_id=d.id AND f.scope=d.scope AND f.scope_id=l.facet
        LIMIT 257''')
    routing = {}
    for library, name, facet, override, inherited in rows:
        if (not isinstance(library, str) or not library.strip() or library in routing
                or facet not in ('movie', 'series', 'anime') or len(routing) >= 256):
            raise ValueError('invalid library snapshot')
        # resolve_indexer_routing_observed selects the first nonempty object
        # BEFORE filtering entries. Even an all-disabled plan wins.
        plan = routing_plan(override)
        source = 'library'
        if not plan:
            plan = routing_plan(inherited)
            source = 'facet' if plan else 'default'
        enabled = sorted(key for key, entry in plan.items()
                         if not isinstance(entry, dict) or entry.get('enabled') is not False)
        routing[library] = dict(name=name, facet=facet, source=source, enabled=enabled,
                                automatic=sorted(automatic.intersection(enabled) if plan else automatic))
    if not routing:
        raise ValueError('missing library routing')
    return routing


def missing_scopes(db, batch, routing, now):
    # targets.rs derives candidates from the catalog. A wanted row supplies
    # state, not identity. Check both its ID and any other claim on the scope.
    keys = [(r['id'], r['titleId'], r['episodeId']) for r in batch]
    result = db.execute('''SELECT x.key,t.id,t.library_id,t.facet,t.monitored,
            e.id,e.monitored,e.season_number,unixepoch(e.air_date),c.id,
            w.id,w.status,w.title_id,w.episode_id,w.media_type,w.collection_id,w.series_movie_link_id,
            other.id, movie.id
        FROM json_each(?) x
        JOIN titles t ON t.id=json_extract(x.value,'$[1]') AND t.deleted_at IS NULL
        LEFT JOIN episodes e ON e.id=json_extract(x.value,'$[2]') AND e.title_id=t.id
        LEFT JOIN collections c ON c.id=e.collection_id AND c.title_id=t.id
        LEFT JOIN wanted_items w ON w.id=json_extract(x.value,'$[0]')
        LEFT JOIN wanted_items other ON other.episode_id=e.id AND other.id IS NOT w.id
        LEFT JOIN wanted_items movie ON t.facet='movie' AND movie.title_id=t.id
            AND movie.episode_id IS NULL AND movie.id IS NOT w.id
        LIMIT ?''', (json.dumps(keys), len(batch) + 1))
    for (pos, title, library, facet, monitored, episode, enabled, season, air, collection,
         item, status, owner, bound, media, parent, link, competing, movie) in result:
        row = batch[pos]
        if (library != row['libraryId'] or library not in routing or routing[library]['facet'] != facet
                or monitored != 1 or episode != row['episodeId'] or competing is not None or movie is not None):
            raise ValueError('inconsistent native scope')
        if episode is not None:
            # policy.rs opens the episode search window six hours before air.
            if (not episode.strip() or facet not in ('series', 'anime') or enabled != 1
                    or collection is None or air is None or air > now + 6 * HOUR
                    or row['seasonNumber'] not in (None, season)):
                raise ValueError('invalid episode scope')
            scope = 'episode:' + episode
        else:
            if facet != 'movie' or row['seasonNumber'] is not None:
                raise ValueError('invalid movie scope')
            scope = 'title:' + title
        if item is None:
            if not episode or row['id'] != scope or row['status'] != 'WANTED':
                raise ValueError('invalid projection')
            status = 'projection'
        elif (status not in ('wanted', 'grabbed', 'paused', 'completed') or status.upper() != row['status']
              or owner != title or bound != episode or media != ('episode' if episode else 'movie')
              or parent not in (None, collection) or link is not None):
            raise ValueError('inconsistent wanted state')
        yield row, status, facet, scope


def native_coverage(db, rows, now):
    # One snapshot of configuration and ledger. These are scheduler timestamps,
    # never Prowlarr contact receipts or evidence of release availability.
    settings = db.execute('''SELECT id,is_enabled,enable_auto_search,disabled_until,
        unixepoch(disabled_until) FROM indexers LIMIT 65''').fetchall()
    if not settings or len(settings) > 64:
        raise ValueError('invalid indexer snapshot size')
    automatic = set()
    active = []
    for provider, enabled, auto, until, expiry in settings:
        if (not isinstance(provider, str) or not provider.strip() or enabled not in (0, 1)
                or auto not in (0, 1) or (until is not None and expiry is None)):
            raise ValueError('invalid indexer settings')
        if enabled and auto:
            if provider in automatic:
                raise ValueError('duplicate auto indexer')
            # Convergence filters on these two flags only. Keep the existing
            # backoff exclusion for the independent scheduler ledger.
            automatic.add(provider)
            if until is None or expiry <= now:
                active.append(provider)
    routing = library_routing(db, automatic)

    scopes = {}
    for start in range(0, len(rows), 100):
        batch = rows[start:start + 100]
        targets = []
        for row, status, facet, scope in missing_scopes(db, batch, routing, now):
            if row['id'] in scopes:
                raise ValueError('duplicate scope')
            entry = dict(native=status, libraryId=row['libraryId'], lastSearchAt=row['lastSearchAt'], providers={})
            scopes[row['id']] = entry
            if status in ('wanted', 'projection', 'completed'):
                entry.update(facet=facet, scopeKey=scope)
                targets.append((row['id'], scope, facet))
        result = db.execute('''SELECT json_extract(x.value,'$[0]'),i.value,c.indexer_id,unixepoch(c.searched_at)
            FROM json_each(?) x CROSS JOIN json_each(?) i
            LEFT JOIN scope_indexer_coverage c ON c.indexer_id=i.value
                AND c.scope_key=json_extract(x.value,'$[1]') AND c.facet=json_extract(x.value,'$[2]')
            LIMIT ?''', (json.dumps(targets), json.dumps(active), len(targets) * len(active) + 1))
        for item, provider, hit, stamp in result:
            entry = scopes[item]
            if provider in entry['providers']:
                raise ValueError('duplicate coverage')
            if hit is None:
                state = 'missing'
            elif stamp is None or stamp > now:
                state = 'invalid'
            else:
                state = 'recent' if now - stamp < 24 * HOUR else 'stale'
            entry['providers'][provider] = dict(state=state, searchedAt=stamp)
    if len(scopes) != len(rows) or any('scopeKey' in s and len(s['providers']) != len(active)
                                       for s in scopes.values()):
        raise ValueError('partial coverage snapshot')
    return scopes, routing


def check_native_coverage(rows, bad, now):
    try:
        with closing(sqlite3.connect(SCRYER_DB, uri=True, timeout=3)) as db:
            db.execute('BEGIN')
            scopes, routing = native_coverage(db, rows, now)
        gaps = dict(wanted=0, projection=0, completed=0)
        for s in scopes.values():
            if 'scopeKey' not in s:
                continue
            if (not routing[s['libraryId']]['automatic'] or not s['providers']
                    or any(p['state'] != 'recent' for p in s['providers'].values())):
                gaps[s['native']] += 1
        save(ROOT / 'native-coverage.json', dict(at=now, scopes=scopes, routing=routing))
        for library, route in routing.items():
            if not route['automatic']:
                bad['routing:' + library] = (f"{route['name']} ({route['facet']}): no automatic providers. "
                                             f"Check {route['source']} indexer.routing and auto-search flags.")
        if any(gaps.values()):
            bad['native-coverage'] = (f"{gaps['wanted']} wanted scopes, {gaps['projection']} projections and "
                                      f"{gaps['completed']} completed missing scopes lack recent scheduler coverage. "
                                      "Inspect native-coverage.json.")
    except Exception as error:
        bad['native-read'] = 'Cannot verify library routing. Check Scryer settings and database.'
        bad['native-coverage'] = (f'Cannot verify native coverage: {type(error).__name__}. '
                                  'Check Scryer settings and database; snapshot not updated.')


def primary_files():
    return query('scryer', '''SELECT t.library_id, f.title_id, m.episode_id, f.file_path,
        unixepoch(f.created_at) FROM media_files f JOIN titles t ON f.title_id=t.id
        LEFT JOIN file_episode_map m ON f.id=m.file_id
        LEFT JOIN episodes e ON e.id=m.episode_id AND e.title_id=t.id
        WHERE t.deleted_at IS NULL AND f.role='primary' AND f.scan_status<>'review_required'
          AND ((t.facet='movie' AND m.file_id IS NULL) OR
               (t.facet IN ('series','anime') AND m.role='primary' AND e.id IS NOT NULL))''')


def inventory(rows, bad):
    # Keep a stable cohort even when Scryer drops an item from MISSING.
    baseline = ROOT / 'baseline.json'
    original = read(baseline) if baseline.exists() else rows
    paths = dict(query('jellyfin/data/jellyfin', "SELECT Path, Id FROM BaseItems WHERE Path LIKE '/srv/%'"))
    files = primary_files()
    unseen = set()
    visible = {}
    for library, title, episode, path, created in files:
        if path not in paths:
            if created and time.time() - created >= 7200:
                unseen.add(path)
        else:
            visible[library, title, episode] = (path, paths[path])
    if unseen:
        bad['jellyfin-scan'] = f'{len(unseen)} imported paths absent from Jellyfin. Check mounts and rescan.'
    ledger = record_inventory(ROOT, original, rows, visible, read(ROOT / 'evidence.json'), int(time.time()))
    conflicts = sum(r['state'] == 'identity-conflict' for r in ledger)
    if conflicts:
        bad['identity'] = f'{conflicts} changed bindings. Compare observations.db with Scryer titles and libraries.'
    if not baseline.exists():
        save(baseline, original)
    save(ROOT / 'ledger.json', ledger)
    print('cohort', len(ledger), 'visible', sum(bool(r['jellyfinId']) for r in ledger))


def record_inventory(root, original, rows, visible, evidence, now):
    with sqlite3.connect(root / 'observations.db') as db:
        db.executescript('''
            CREATE TABLE IF NOT EXISTS cohort(item TEXT PRIMARY KEY, initial TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS changes(seq INTEGER PRIMARY KEY, item TEXT NOT NULL,
                observed INTEGER NOT NULL, value TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS timeline ON changes(item,seq);
        ''')
        db.executemany('INSERT OR IGNORE INTO cohort VALUES (?,?)',
                       [(r['id'], json.dumps(r)) for r in original + rows])
        current = {r['id']: r for r in rows}
        ledger = []
        for item, initial in db.execute('SELECT item,initial FROM cohort'):
            entry = observation(json.loads(initial), current, visible, evidence, now)
            ledger.append(entry)
            value = json.dumps(entry, sort_keys=True)
            previous = db.execute('SELECT value FROM changes WHERE item=? ORDER BY seq DESC LIMIT 1',
                                  (item,)).fetchone()
            if previous != (value,):
                db.execute('INSERT INTO changes(item,observed,value) VALUES (?,?,?)', (item, now, value))
        return ledger


def observation(r, current, visible, evidence, now):
    if r['id'] in current and any(current[r['id']][key] != r[key] for key in ('titleId', 'episodeId', 'libraryId')):
        return dict(id=r['id'], state='identity-conflict', jellyfinId=None, current=current[r['id']])
    hit = visible.get((r['libraryId'], r['titleId'], r['episodeId']))
    present = bool(hit and Path(hit[0]).is_file())
    proof = evidence.get(r['id'], {})
    state = 'visible' if present else 'unresolved'
    if not present and r['id'] in current and unavailable(proof, now):
        state = 'unavailable'
    return dict(id=r['id'], libraryId=r['libraryId'], evidence=proof,
                jellyfinId=hit[1] if present else None, state=state, current=current.get(r['id']))


def retained_payloads(root, since):
    # Include all categories, including the lower-case paths created after
    # nzbfast updates. Never follow a link or trust a release-supplied path.
    folders = files = size = 0
    oldest = None
    for category in root.iterdir():
        if category.is_symlink() or not category.is_dir():
            continue
        for entry in category.iterdir():
            if entry.is_symlink() or not entry.is_dir():
                continue
            stamps = []
            total = 0
            for file in entry.rglob('*'):
                if file.is_symlink() or not file.is_file():
                    continue
                st = file.stat()
                stamps.append(st.st_mtime)
                total += st.st_blocks * 512
            if stamps and max(stamps) < since:
                folders += 1
                files += len(stamps)
                size += total
                oldest = min(oldest or min(stamps), min(stamps))
    return folders, files, size, oldest


def check_staging(bad):
    base = Path('/srv/basin/downloads/usenet/nzbfast')
    folders, files, size, oldest = retained_payloads(base, time.time() - 2 * HOUR)
    if folders:
        date = time.strftime('%Y-%m-%d', time.gmtime(oldest))
        bad['nzbfast-staging'] = (f'{folders} folders over 2h old, {files} files, '
            f'{size / 1024**3:.1f} GiB; oldest {date}. Check nzbfast and Scryer cleanup receipts.')
    failures = query('scryer', '''SELECT count(*),min(updated_at) FROM download_cleanup
        WHERE status='completed' AND outcome IN ('entry_removed_payload_partially_retained',
        'entry_absent_payload_unverified','entry_removed_payload_unverified','cleanup_abandoned')
        AND unixepoch(updated_at)>unixepoch()-86400''')[0]
    if failures[0]:
        bad['cleanup'] = (f'{failures[0]} cleanups incomplete in 24h, oldest {failures[1]}. '
                          'Inspect retained payloads. Require Preview before removal.')


def workflow_failures(bad):
    # Match media-reliability/refresh.py's scheduled runs. The 24h window
    # bounds history, not the search for outstanding scheduled failures.
    rows = query('scryer', f'''WITH runs AS (
        SELECT CASE WHEN trigger_source IN ('scheduled_startup','scheduled_interval') AND (
                operation_type GLOB 'background_library_refresh_movies:?*' OR
                operation_type GLOB 'background_library_refresh_series:?*' OR
                operation_type GLOB 'background_library_refresh_anime:?*')
            THEN operation_type END AS scope,
            {STATUS_SQL} AS status, created_at, julianday(created_at) AS stamp, error_text LIKE '%401%' AS auth
        FROM workflow_operations WHERE status='failed' OR
            (status='completed' AND trigger_source IN ('scheduled_startup','scheduled_interval')
             AND operation_type GLOB 'background_library_refresh_*')
    ), completions AS (
        SELECT scope, max(stamp) AS completion FROM runs
        WHERE scope IS NOT NULL AND status='completed' AND stamp<=julianday('now')
        GROUP BY scope
    ), failures AS (
        SELECT scope, created_at, auth, stamp>julianday('now','-1 day') AS recent,
            CASE WHEN completion>stamp THEN datetime(completion) END AS later_run
        FROM runs LEFT JOIN completions USING(scope) WHERE status='failed'
    )
    SELECT scope, later_run, count(1), min(created_at), count(1) FILTER (WHERE auth)
    FROM failures WHERE recent OR recent IS NULL OR (scope IS NOT NULL AND later_run IS NULL)
    GROUP BY scope, later_run''')
    history = []
    active = []
    for scope, later, count, oldest, unauthorized in rows:
        if scope is None:
            bad['workflow'] = (f'{count} other workflow failures in 24h or undated; oldest {oldest}. '
                               'Inspect failed operations and their triggers in Scryer.')
            continue
        history.append(dict(operation=scope, failures=count, oldest=oldest, http401=unauthorized,
                            laterScheduledRunUtc=later, metadataAuth='not verified by scan'))
        if not later:
            active.append(scope.split(':', 1)[1])
    if active:
        bad['refresh'] = (f'No later scheduled completion for {len(active)} libraries: {", ".join(active)}. '
                          'Inspect refresh errors and library paths. Verify metadata authentication separately.')
    return history


def pending_delay(value):
    # Accept Scryer's RFC3339 and SQLite's UTC datetime, not time-only or relative dates.
    if not isinstance(value, str) or not re.fullmatch(
            r'[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}'
            r'(?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])?', value):
        return None
    try:
        delay = datetime.fromisoformat(value)
        return delay.astimezone(timezone.utc) if delay.tzinfo else delay.replace(tzinfo=timezone.utc)
    except (ValueError, OverflowError):
        return None


def pending_releases(bad):
    rows = query('scryer', '''SELECT status, delay_until, unixepoch() FROM pending_releases
        WHERE status IS NULL OR status NOT IN ('standby','grabbed','superseded','expired','dismissed')''')
    review = invalid = unknown = 0
    late = {'waiting': 0, 'processing': 0}
    oldest = None
    for status, value, now in rows:
        if status not in late and status != 'needs_review':
            unknown += 1
            continue
        # Scryer 0.21.15 parks review for a human. Processing can inherit a standby
        # date. Neither delay_until nor wanted status proves time in state or import.
        delay = pending_delay(value)
        if delay is None:
            invalid += 1
        if status == 'needs_review':
            review += 1
        elif delay is not None and delay.timestamp() < now - HOUR:
            late[status] += 1
            if oldest is None or delay < oldest:
                oldest = delay

    issues = []
    if oldest:
        counts = ', '.join(f'{count} {status}' for status, count in late.items() if count)
        issues.append(f'{counts} with delay_until over 1h ago (oldest {oldest.isoformat()})')
    if review:
        issues.append(f'{review} need human review')
    if invalid:
        issues.append(f'{invalid} missing or invalid delay_until')
    if unknown:
        issues.append(f'{unknown} unknown statuses')
    if issues:
        bad['pending'] = '; '.join(issues) + ('. Review coverage, delays and import evidence in Scryer. '
                                             'Dismissal blocklists the release.')


def operations(api, bad):
    counts = api.graphql('{pendingImportCounts{movie series anime} acquisitionSettings{enabled}}')
    enabled = counts['acquisitionSettings']['enabled']
    pending = counts['pendingImportCounts']
    if (type(enabled) is not bool or pending.keys() != {'movie', 'series', 'anime'}
            or any(type(n) is not int or n < 0 for n in pending.values())):
        raise ValueError('incomplete operations snapshot')
    if not enabled:
        bad['acquisition'] = 'Acquisition disabled. Inspect the maintenance hold.'
    review = sum(pending.values())
    if review:
        bad['review'] = f'{review} pending imports. Review bindings in the owning libraries.'
    pending_releases(bad)
    for link, table, where, date, action in [
        ('import', 'imports', "status='processing' AND unixepoch(created_at)<=unixepoch()-7200", 'created_at', 'Check blocked imports and staging.'),
        ('blocked', 'download_submissions', "tracked_state='import_blocked' AND unixepoch(tracked_state_at)<=unixepoch()-7200", 'tracked_state_at', 'Review failed import evidence.'),
        ('client', 'download_clients', "is_enabled AND status!='healthy'", 'updated_at', 'Check Scryer client connectivity.'),
    ]:
        count, oldest = query('scryer', f'SELECT count(*),min({date}) FROM {table} WHERE {where}')[0]
        if count:
            bad[link] = f'{count} affected; oldest {oldest}. {action}'
    leftovers = [d for category in LEGACY_STAGING.iterdir() if category.is_dir() and not category.is_symlink()
                 for d in category.iterdir() if d.is_dir()]
    if leftovers:
        bad['staging'] = f'{len(leftovers)} legacy folders. Reconcile against imports; require Preview before cleanup.'
    return workflow_failures(bad)


def enough_space():
    return shutil.disk_usage('/srv').free >= 100 * 1024**3


def active_search():
    return bool(query('scryer', "SELECT 1 FROM workflow_operations WHERE job_key='acquisition_search' AND status IN ('queued','running') LIMIT 1"))


def worker_faults(active, stamp, now):
    faults = {}
    if not active:
        faults['timer'] = 'media-pipeline.timer stopped. Check systemctl status media-pipeline.timer after automatic start.'
    if stamp is None or not 0 <= now - stamp < 540:
        faults['worker'] = 'No recent completed monitoring cycle. Inspect journalctl -u media-pipeline including notification errors.'
    return faults


def reserve_restart(unit, now):
    with sqlite3.connect(ROOT / 'recovery.db') as db:
        db.execute('CREATE TABLE IF NOT EXISTS starts(unit TEXT, at INTEGER)')
        db.execute('BEGIN IMMEDIATE')
        db.execute('DELETE FROM starts WHERE at<=?', (now-HOUR,))
        count, last = db.execute('SELECT count(*), max(at) FROM starts WHERE unit=?', (unit,)).fetchone()
        if count >= 3 or (last is not None and now-last < 120):
            return False
        db.execute('INSERT INTO starts VALUES (?,?)', (unit, now))
        return True


def restore_timer(unit, now, faults):
    if not reserve_restart(unit, now):
        faults[unit] = 'Restart budget exhausted. Inspect systemctl status ' + unit
        return
    if subprocess.run(['systemctl', '--no-block', 'start', unit], timeout=5).returncode:
        faults[unit] = 'Timer restart failed. Inspect systemctl status ' + unit


def supervise(notifier, now):
    try:
        stamp = (ROOT / 'completed').stat().st_mtime
    except OSError:
        stamp = None
    active = subprocess.run(['systemctl', 'is-active', '--quiet', 'media-pipeline.timer'], timeout=5).returncode == 0
    faults = worker_faults(active, stamp, time.time())
    print(json.dumps(dict(at=now, problems=faults)), flush=True)
    if not active:
        restore_timer('media-pipeline.timer', now, faults)
    for timer in os.environ.get('MEDIA_WATCH_TIMERS', '').split():
        if subprocess.run(['systemctl', 'is-active', '--quiet', timer], timeout=5).returncode:
            faults[timer] = 'Timer stopped. Check systemctl status ' + timer
            restore_timer(timer, now, faults)
    alerts(notifier, faults, ROOT / 'supervisor.json', onset=now)


def alerts(notifier, bad, path=ROOT / 'alerts.json', *, incomplete=False, onset=None):
    active = read(path)
    failures = []
    incomplete = incomplete or 'scryer-api' in bad or 'infrastructure' in bad
    for link in sorted(set(active) | set(bad)):
        if link.startswith('routing:') and 'native-read' in bad:
            continue
        if link == 'orphan-imports' and 'movie-holds' in bad and link not in bad:
            # A failed hold check may not have read the import snapshot.
            continue
        if incomplete and link not in bad:
            continue
        if link in bad:
            if link in active:
                continue
            seq = notifier.send(f'unzen media: {link}', bad[link])
            if not seq:
                failures.append(link)
                continue
            with (path.parent / 'publications.lock').open('a') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                receipts = path.parent / 'publications.json'
                records = read(receipts)
                records.setdefault(str(seq), onset if onset is not None else int(time.time()))
                save(receipts, records)
                # Keep the association after the active alert is cleared, even
                # if the watcher was offline for the entire incident.
                with sqlite3.connect(path.parent / 'producer.db') as journal:
                    journal.execute('CREATE TABLE IF NOT EXISTS sent(seq TEXT PRIMARY KEY, link TEXT, onset INTEGER, resolved INTEGER)')
                    journal.execute('INSERT OR IGNORE INTO sent VALUES(?,?,?,NULL)', (seq, link, records[str(seq)]))
            active[link] = seq
            print('published', link, seq, flush=True)
        elif notifier.clear(active[link]):
            print('cleared', link, flush=True)
            journal_path = path.parent / 'producer.db'
            if journal_path.exists():
                with sqlite3.connect(journal_path) as journal:
                    journal.execute('UPDATE sent SET resolved=? WHERE seq=?', (int(time.time()), active[link]))
            del active[link]
        else:
            failures.append(link)
        save(path, active)
    if failures:
        raise RuntimeError('notification failure: ' + ','.join(failures))


def main():
    now = int(time.time())
    notifier = runpy.run_path(sys.argv[2])['Notifier'](sys.argv[3], 'media-pipeline', 8)
    if sys.argv[1] == '--supervise':
        return supervise(notifier, now)
    monitor(notifier, lambda: runpy.run_path(sys.argv[1])['Scryer'].saved(), now)


def monitor(notifier, connect, now):
    bad = {}
    missing_count = None
    refresh_history = None
    try:
        infrastructure(bad, now)
    except Exception as error:
        bad['infrastructure'] = f'Check units, vpn and storage: {type(error).__name__}.'
    # Idle indexers need a real search to generate evidence; don't deadlock
    # recovery on the very Prowlarr history the search will create.
    ready = not (bad.keys() - set(INDEXERS))
    media_movie_holds.check(ROOT, SCRYER_DB, bad)
    try:
        check_staging(bad)
    except Exception as exc:
        bad['infrastructure'] = f'Cannot verify staging: {type(exc).__name__}. Check mounts.'
        ready = False
    try:
        api = connect()
        refresh_history = operations(api, bad)
        rows = backlog(api, bad, now)
        try:
            inventory(rows, bad)
        except Exception as error:
            bad['jellyfin-scan'] = f'Check library ledger and Jellyfin DB: {type(error).__name__}.'
        else:
            save(ROOT / 'missing.json', rows)
            missing_count = len(rows)
            check_native_coverage(rows, bad, now)
        if ready and missing_count is not None and not {'acquisition', 'client', 'identity'} & bad.keys():
            capacity = enough_space()
            if not capacity:
                bad['capacity'] = 'Under 100 GiB staging space. New backlog grabs paused; inspect downloads.'
            # Observation only until submission uses the evaluated search session.
            if rows:
                media_acquisition.run(
                    api, rows, bad, int(time.time()), False, ROOT, query,
                    lambda: isolation() and enough_space() and not active_search(),
                )
    except Exception as error:
        reason = f'HTTP {error.code}' if isinstance(error, HTTPError) else type(error).__name__
        bad['scryer-api'] = f'Check missing list, credentials and acquisition jobs: {reason}.'
    sample = dict(at=now, missing=missing_count, problems=bad, refreshFailures=refresh_history)
    print(json.dumps(sample), flush=True)
    with (ROOT / 'history.jsonl').open('a') as history:
        history.write(json.dumps(sample) + '\n')
    alerts(notifier, bad, ROOT / 'alerts.json', incomplete=missing_count is None, onset=now)
    (ROOT / 'completed').touch()


if __name__ == '__main__':
    main()
