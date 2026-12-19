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

ROOT = Path('/var/lib/media-pipeline')
HOUR = 3600
INDEXERS = ('NZBGeek', 'altHUB', 'NinjaCentral')
MISSING = '''query($offset:Int!){wantedItems(wantedKind:MISSING,limit:100,offset:$offset){
  totalCount hasMore items{id titleId episodeId seasonNumber libraryId status lastSearchAt
  latestReleaseDecision{decisionCode releaseTitle createdAt}}}}'''


def epoch(value):
    return datetime.fromisoformat(value).timestamp() if value else 0


def missing(api):
    rows = []
    while True:
        page = api.graphql(MISSING, {'offset': len(rows)})['wantedItems']
        rows.extend(page['items'])
        if not page['hasMore']:
            if len(rows) != page['totalCount'] or len({r['id'] for r in rows}) != len(rows):
                raise ValueError('inconsistent wanted snapshot')
            return rows
        if not page['items']:
            raise ValueError('empty page')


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
    actions = dict(search='Inspect automatic searches and indexer coverage.',
                   decision='Check empty results and routing in Scryer.',
                   grab='Inspect eligibility and pending delays before retrying.',
                   failed='Check failed submissions and blocklist; find another release.',
                   inventory='Compare completed records with library files and Jellyfin.')
    for key, items in groups.items():
        if items:
            oldest = min(items, key=lambda r: epoch(r['lastSearchAt']))
            bad[key] = f"{len(items)} affected; oldest {oldest['id']} ({oldest['lastSearchAt'] or 'never'}). {actions[key]}"
    save(ROOT / 'missing.json', rows)
    return rows


def inventory(rows, bad):
    # Keep a stable cohort even when Scryer drops an item from MISSING.
    baseline = ROOT / 'baseline.json'
    if not baseline.exists():
        save(baseline, rows)
    original = read(baseline)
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
    current = {r['id']: r for r in rows}
    ledger = []
    for r in original:
        hit = visible.get((r['libraryId'], r['titleId'], r['episodeId']))
        present = bool(hit and Path(hit[0]).is_file())
        ledger.append(dict(id=r['id'], libraryId=r['libraryId'],
                           jellyfinId=hit[1] if present else None,
                           state='visible' if present else 'unresolved',
                           current=current.get(r['id'])))
    save(ROOT / 'ledger.json', ledger)
    print('cohort', len(ledger), 'visible', sum(bool(r['jellyfinId']) for r in ledger))


def operations(api, bad):
    counts = api.graphql('{pendingImportCounts{movie series anime} acquisitionSettings{enabled}}')
    if not counts['acquisitionSettings']['enabled']:
        bad['acquisition'] = 'Acquisition disabled. Inspect the maintenance hold.'
    review = sum(counts['pendingImportCounts'].values())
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
    base = Path('/srv/basin/downloads/usenet/completed')
    leftovers = [d for category in base.iterdir() if category.is_dir() and not category.is_symlink()
                 for d in category.iterdir() if d.is_dir()]
    if leftovers:
        bad['staging'] = f'{len(leftovers)} legacy folders. Reconcile against imports; require Preview before cleanup.'


def search(api, rows, bad, now):
    path = ROOT / 'attempts.json'
    attempts = {k: v for k, v in read(path).items() if now - v < 24 * HOUR}
    selected = due(rows, attempts, now)
    if not selected or not isolation():
        return
    if query('scryer', "SELECT 1 FROM workflow_operations WHERE job_key LIKE 'acquisition_search%' AND status IN ('queued','running') LIMIT 1"):
        return
    key, target = selected
    # Write before the mutation: a lost response must not resubmit the job.
    attempts[key] = now
    save(path, attempts)
    job = api.mutate('triggerAcquisitionSearch', 'TriggerAcquisitionSearchInput', target, 'id state total')
    print('submitted', job, flush=True)
    save(ROOT / 'job.json', job)


def alerts(notifier, bad):
    path = ROOT / 'alerts.json'
    active = read(path)
    failures = []
    incomplete = 'scryer-api' in bad or 'infrastructure' in bad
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
    bad = {}
    rows = []
    try:
        infrastructure(bad, now)
    except Exception as error:
        bad['infrastructure'] = f'Check units, vpn and storage: {type(error).__name__}.'
    # Idle indexers need a real search to generate evidence; don't deadlock
    # recovery on the very Prowlarr history the search will create.
    ready = not (bad.keys() - set(INDEXERS))
    try:
        api = runpy.run_path(sys.argv[1])['Scryer'].saved()
        operations(api, bad)
        rows = backlog(api, bad, now)
        try:
            inventory(rows, bad)
        except Exception as error:
            bad['jellyfin-scan'] = f'Check library ledger and Jellyfin DB: {type(error).__name__}.'
        if ready and not {'acquisition', 'client'} & bad.keys():
            search(api, rows, bad, now)
    except Exception as error:
        bad['scryer-api'] = f'Check missing list, credentials and acquisition jobs: {type(error).__name__}.'
    sample = dict(at=now, missing=len(rows), problems=bad)
    print(json.dumps(sample), flush=True)
    with (ROOT / 'history.jsonl').open('a') as history:
        history.write(json.dumps(sample) + '\n')
    alerts(notifier, bad)


if __name__ == '__main__':
    main()
