"""Watch the live acquisition path. Only Scryer may select and submit releases."""

import json
import os
import runpy
import shutil
import sqlite3
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path
from urllib.error import HTTPError

ROOT = Path('/var/lib/media-pipeline')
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
        recent = query('prowlarr', '''SELECT h.Successful, unixepoch(h.Date)
            FROM History h JOIN Indexers i ON h.IndexerId=i.Id
            WHERE i.Name=? ORDER BY h.Date DESC LIMIT 1''', (name,))
        if not recent or not recent[0][0] or now - recent[0][1] >= 540:
            bad[name] = 'Check Prowlarr history, quota and VPN. No recent successful response.'
    for path in ('/srv', '/srv/range/media/tv', '/srv/range/media/movies'):
        if shutil.disk_usage(path).free < 1024**3 or not os.access(path, os.W_OK):
            bad[path] = 'Import path unavailable. Restore space or mount; do not delete media.'


def classify(rows, submissions, now):
    groups = {'search': [], 'decision': [], 'grab': [], 'failed': [], 'inventory': []}
    for r in rows:
        if now - epoch(r['lastSearchAt']) >= 24 * HOUR:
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
    groups = classify(rows, submissions, now)
    evidence = read(ROOT / 'evidence.json')
    groups['search'] = [r for r in groups['search'] if not proof_complete(evidence.get(r['id'], {}), now)]
    actions = dict(search='Inspect automatic searches and indexer coverage.',
                   decision='Check empty results and routing in Scryer.',
                   grab='Inspect eligibility and pending delays before retrying.',
                   failed='Check failed submissions and blocklist; find another release.',
                   inventory='Compare completed records with library files and Jellyfin.')
    for key, items in groups.items():
        if items:
            oldest = min(items, key=lambda r: epoch(r['lastSearchAt']))
            bad[key] = f"{len(items)} affected; oldest {oldest['id']} ({oldest['lastSearchAt'] or 'never'}). {actions[key]}"
    return rows


def inventory(rows, bad):
    # Keep a stable cohort even when Scryer drops an item from MISSING.
    baseline = ROOT / 'baseline.json'
    original = read(baseline) if baseline.exists() else rows
    paths = dict(query('jellyfin/data/jellyfin', "SELECT Path, Id FROM BaseItems WHERE Path LIKE '/srv/%'"))
    files = query('scryer', '''SELECT t.library_id, f.title_id, m.episode_id, f.file_path,
        unixepoch(f.created_at) FROM media_files f JOIN titles t ON f.title_id=t.id
        LEFT JOIN file_episode_map m ON f.id=m.file_id''')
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


def proof_complete(proof, now):
    return (0 <= now - proof.get('searched', 0) < 24 * HOUR
            and set(proof.get('indexers', {})) == set(INDEXERS)
            and all(x['complete'] for x in proof['indexers'].values()))


def unavailable(proof, now):
    return (proof_complete(proof, now) and not proof.get('eligible')
            and bool(proof.get('decisions')) and not proof.get('error')
            and set(proof['decisions']) <= {'quality_blocked', 'episode_mismatch',
                'title_mismatch', 'db_blocklisted', 'ambiguous_identity'})


def exact_search(api, row, now):
    title, episode = row['titleId'], row['episodeId']
    target = {'titleId': title}
    prefix = title + ':movie:title:-:-:-'
    if episode:
        season, number = query('scryer', 'SELECT season_number,episode_number FROM episodes '
                               'WHERE id=? AND title_id=?', (episode, title))[0]
        if not season or not number:
            raise ValueError('missing episode numbers')
        target.update(season=season, episode=number)
        prefix = f'{title}:series:episode:{season}:{number}:'
    elif row['seasonNumber'] is not None or not query('scryer',
            "SELECT 1 FROM titles WHERE id=? AND facet='movie'", (title,)):
        raise ValueError('unresolved scope')
    candidates = api.graphql('''query($i:SearchReleasesInput!){searchReleases(input:$i){
        autoDecisionCode autoEligible}}''', {'i': target})['searchReleases']
    runs = query('scryer', '''SELECT i.name,r.result_count,r.completion_state,r.search_session_id
        FROM indexer_search_runs r JOIN indexers i ON i.id=r.indexer_id
        WHERE unixepoch(r.created_at)>=? AND substr(r.scope_key,1,length(?))=?
        ORDER BY r.created_at DESC''', (now, prefix, prefix))
    indexers = {}
    for name, count, state, session in runs:
        if not session or session != runs[0][3]:
            continue
        entry = indexers.setdefault(name, dict(results=0, complete=True))
        entry['results'] += count or 0
        entry['complete'] &= state == 'complete'
    codes = sorted({c['autoDecisionCode'] or 'unknown' for c in candidates})
    return dict(searched=now, indexers=indexers, decisions=codes,
                session=runs[0][3] if runs else None,
                eligible=any(c['autoEligible'] and c['autoDecisionCode']=='eligible'
                             for c in candidates))


def can_submit(row):
    # Never substitute an episode owned by a different library, even if the
    # show shares its TVDB identity. Scryer evaluates the actual release.
    if not row['episodeId'] or not row['libraryId']:
        return False
    return bool(query('scryer', '''SELECT 1 FROM episodes e JOIN titles t ON t.id=e.title_id
        JOIN wanted_items w ON w.episode_id=e.id AND w.title_id=t.id
        WHERE w.id=? AND w.status IN ('wanted','completed') AND t.library_id=?
          AND t.monitored AND e.monitored AND t.deleted_at IS NULL
          AND t.id=? AND e.id=? AND date(e.air_date)<=date('now')
          AND NOT EXISTS (SELECT 1 FROM file_episode_map WHERE episode_id=e.id)
          AND NOT EXISTS (SELECT 1 FROM pending_releases WHERE wanted_item_id=w.id
              AND status IN ('waiting','processing'))
          AND NOT EXISTS (SELECT 1 FROM download_submissions WHERE title_id=t.id
              AND (episode_id=e.id OR episode_id IS NULL)
              AND (tracked_state IS NULL OR tracked_state NOT IN ('failed','imported')))
          AND NOT EXISTS (SELECT 1 FROM download_submissions WHERE episode_id=e.id
              AND unixepoch(submitted_at)>unixepoch()-86400)''',
        (row['id'], row['libraryId'], row['titleId'], row['episodeId'])))


def follow_up(api, rows, bad, now, allow_download):
    path = ROOT / 'evidence.json'
    evidence = read(path)
    # Work oldest-first, including rows marked completed but still MISSING.
    # A timed-out attempt moves to the back, not into the evidence column.
    def priority(row):
        proof = evidence.get(row['id'], {})
        return (epoch(row['lastSearchAt']) >= now - 18*HOUR,
                proof.get('attempt', 0), epoch(row['lastSearchAt']))
    submitted = False
    deadline = time.monotonic()+55
    count = 0
    for row in sorted(rows, key=priority):
        key = row['id']
        old = evidence.get(key, {})
        if now - old.get('attempt', 0) < (18*HOUR if proof_complete(old, now) else HOUR):
            continue
        if count >= 5 or time.monotonic() >= deadline:
            break
        count += 1
        entry = dict(attempt=int(time.time()))
        evidence[key] = entry
        save(path, evidence)
        try:
            entry.update(exact_search(api, row, entry['attempt']))
            save(path, evidence)
            if (not submitted and allow_download and entry['eligible']
                    and proof_complete(entry, int(time.time())) and can_submit(row) and not active_search()
                    and isolation() and enough_space()):
                submitted = True
                entry['submission'] = 'verify'
                save(path, evidence)
                entry['submission'] = api.mutate('queueBestRelease', 'QueueBestReleaseInput', {
                    'titleId': row['titleId'], 'scope': {'episode': row['episodeId']},
                    'replaceInProgress': False}, 'status jobId')
        except Exception as exc:
            entry['error'] = type(exc).__name__
        save(path, evidence)
    incomplete = [r for r in rows if r['id'] in evidence and not proof_complete(
        evidence[r['id']], int(time.time()))]
    if incomplete:
        bad['partial-search'] = f"{len(incomplete)} incomplete indexer receipts. Check evidence.json."
    return evidence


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
    for link, table, where, date, action in [
        ('pending', 'pending_releases', "status IN ('waiting','needs_review') AND unixepoch(delay_until)<=unixepoch()-3600", 'delay_until', 'Check coverage and dismiss obsolete releases in Scryer.'),
        ('import', 'imports', "status='processing' AND unixepoch(created_at)<=unixepoch()-7200", 'created_at', 'Check blocked imports and staging.'),
        ('blocked', 'download_submissions', "tracked_state='import_blocked' AND unixepoch(tracked_state_at)<=unixepoch()-7200", 'tracked_state_at', 'Review failed import evidence.'),
        ('refresh', 'workflow_operations', "status='failed' AND unixepoch(created_at)>unixepoch()-86400", 'created_at', 'Check library paths and metadata authentication.'),
        ('client', 'download_clients', "is_enabled AND status!='healthy'", 'updated_at', 'Check Scryer client connectivity.'),
    ]:
        count, oldest = query('scryer', f'SELECT count(*),min({date}) FROM {table} WHERE {where}')[0]
        if count:
            bad[link] = f'{count} affected; oldest {oldest}. {action}'
    leftovers = [d for category in LEGACY_STAGING.iterdir() if category.is_dir() and not category.is_symlink()
                 for d in category.iterdir() if d.is_dir()]
    if leftovers:
        bad['staging'] = f'{len(leftovers)} legacy folders. Reconcile against imports; require Preview before cleanup.'


def enough_space():
    return shutil.disk_usage('/srv').free >= 100 * 1024**3


def active_search():
    return bool(query('scryer', "SELECT 1 FROM workflow_operations WHERE job_key='acquisition_search' AND status IN ('queued','running') LIMIT 1"))


def search(api, rows, bad, now):
    path = ROOT / 'attempts.json'
    attempts = {k: v for k, v in read(path).items() if now - v < 24 * HOUR}
    selected = due(rows, attempts, now)
    if not selected or not isolation() or not enough_space():
        return
    key, target = selected
    # Write before the mutation: a lost response must not resubmit the job.
    attempts[key] = now
    save(path, attempts)
    job = api.mutate('triggerAcquisitionSearch', 'TriggerAcquisitionSearchInput', target, 'id state total')
    print('submitted', job, flush=True)
    save(ROOT / 'job.json', job)


def worker_faults(active, stamp, now):
    faults = {}
    if not active:
        faults['timer'] = 'media-pipeline.timer stopped. Check systemctl status media-pipeline.timer after automatic start.'
    if stamp is None or not 0 <= now - stamp < 540:
        faults['worker'] = 'No recent completed monitoring cycle. Inspect journalctl -u media-pipeline including notification errors.'
    return faults


def supervise(notifier, now):
    try:
        stamp = (ROOT / 'completed').stat().st_mtime
    except OSError:
        stamp = None
    active = subprocess.run(['systemctl', 'is-active', '--quiet', 'media-pipeline.timer'], timeout=5).returncode == 0
    faults = worker_faults(active, stamp, time.time())
    print(json.dumps(dict(at=now, problems=faults)), flush=True)
    if not active:
        subprocess.run(['systemctl', '--no-block', 'start', 'media-pipeline.timer'], timeout=5)
    alerts(notifier, faults, ROOT / 'supervisor.json')


def alerts(notifier, bad, path=ROOT / 'alerts.json', *, incomplete=False):
    active = read(path)
    failures = []
    incomplete = incomplete or 'scryer-api' in bad or 'infrastructure' in bad
    for link in sorted(set(active) | set(bad)):
        if incomplete and link not in bad:
            continue
        if link in bad:
            if link in active:
                continue
            seq = notifier.send(f'unzen media: {link}', bad[link])
            if not seq:
                failures.append(link)
                continue
            active[link] = seq
            print('published', link, seq, flush=True)
        elif notifier.clear(active[link]):
            print('cleared', link, flush=True)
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
    try:
        infrastructure(bad, now)
    except Exception as error:
        bad['infrastructure'] = f'Check units, vpn and storage: {type(error).__name__}.'
    # Idle indexers need a real search to generate evidence; don't deadlock
    # recovery on the very Prowlarr history the search will create.
    ready = not (bad.keys() - set(INDEXERS))
    try:
        check_staging(bad)
    except Exception as exc:
        bad['infrastructure'] = f'Cannot verify staging: {type(exc).__name__}. Check mounts.'
        ready = False
    try:
        api = connect()
        operations(api, bad)
        rows = backlog(api, bad, now)
        try:
            inventory(rows, bad)
        except Exception as error:
            bad['jellyfin-scan'] = f'Check library ledger and Jellyfin DB: {type(error).__name__}.'
        else:
            save(ROOT / 'missing.json', rows)
            missing_count = len(rows)
        if ready and missing_count is not None and not {'acquisition', 'client', 'identity'} & bad.keys():
            capacity = enough_space()
            if not capacity:
                bad['capacity'] = 'Under 100 GiB staging space. New backlog grabs paused; inspect downloads.'
            elif not active_search():
                search(api, rows, bad, now)
            follow_up(api, rows, bad, now, capacity and not active_search())
    except Exception as error:
        reason = f'HTTP {error.code}' if isinstance(error, HTTPError) else type(error).__name__
        bad['scryer-api'] = f'Check missing list, credentials and acquisition jobs: {reason}.'
    sample = dict(at=now, missing=missing_count, problems=bad)
    print(json.dumps(sample), flush=True)
    with (ROOT / 'history.jsonl').open('a') as history:
        history.write(json.dumps(sample) + '\n')
    alerts(notifier, bad, ROOT / 'alerts.json', incomplete=missing_count is None)
    (ROOT / 'completed').touch()


if __name__ == '__main__':
    main()
