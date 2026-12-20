"""Observe monitor timers without managing them. Publish and verify incidents."""
import http.client
import json
import os
import runpy
import sqlite3
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit

import history
import refresh
import outages
from evidence import DAY, Evidence, automatic_proof

ROOT = Path('/var/lib/media-pipeline')


def pipeline(root, now):
    with (root / 'history.jsonl').open('rb') as history:
        history.seek(max(0, os.fstat(history.fileno()).st_size - 262144))
        last = json.loads(history.read().splitlines()[-1])
    faults = set(last['problems'].keys())
    if type(last['missing']) is not int or last['missing'] < 0:
        faults.add('inventory-unknown')
    if not all(0 <= now - at < 540 for at in (last['at'], (root / 'completed').stat().st_mtime)):
        faults.add('worker')
    published = {}
    for name in ('alerts.json', 'supervisor.json'):
        path = root / name
        if path.exists():
            published.update(json.loads(path.read_text()))
    path = root / "publications.json"
    onsets = json.loads(path.read_text()) if path.exists() else {}
    if any(type(onsets.get(seq)) is not int or not 0 < onsets[seq] <= now for seq in published.values()):
        faults.add("publication-unknown")
    return faults, published, onsets


def poll(events, now):
    directory = Path(os.environ['CREDENTIALS_DIRECTORY'])
    token = (directory / 'subscriber').read_text().strip()
    url = urlsplit(os.environ['NOTIFY_URL'])
    if not token or token == (directory / 'token').read_text().strip() or url.scheme != 'https':
        raise ValueError('independent HTTPS subscriber required')
    # Never forward the credential on a redirect or persist unrelated messages.
    client = http.client.HTTPSConnection(url.hostname, url.port, timeout=5)
    try:
        client.request('GET', f'/notify/json?poll=1&since={now - 1800}',
                       headers={'Authorization': 'Bearer ' + token})
        response = client.getresponse()
        if response.status != 200:
            raise ValueError('subscriber rejected')
        pending = events.pending()
        for line in response:
            item = json.loads(line)
            if (item.get('topic') == 'notify' and item.get('event') == 'message'
                    and item.get('sequence_id') in pending and type(item.get('time')) is int):
                events.receive(int(time.time()), [item])
    finally:
        client.close()


def collect_request(db, day, now):
    path = Path('/var/lib/media-fixture') / f'{day}.json'
    if not path.exists():
        return False
    with path.open('rb') as stream:
        result = json.loads(stream.read(4096))
    if not (day <= result['started'] <= result['finished'] <= now < day + DAY
            and automatic_proof(result)):
        return False
    with db:
        db.execute('insert or ignore into requests values(?,?,?,?)',
                   (day, result['started'], result['finished'], json.dumps(result)))
    return True


def active(unit):
    return subprocess.check_output(['systemctl', 'show', '-p', 'ActiveState', '--value', unit],
                                   text=True, timeout=3).strip() == 'active'


def replay_resolved(events, root, now):
    journal = root / 'producer.db'
    if not journal.exists():
        return
    with sqlite3.connect(journal.as_uri() + '?mode=ro', uri=True, timeout=2) as source:
        for seq, link, onset, resolved in source.execute(
                'select seq,link,onset,resolved from sent where resolved>=? and resolved<=?', (now-DAY, now)):
            if not 0 < onset <= resolved:
                raise ValueError('invalid publication chronology')
            with events.db:
                events.db.execute('''insert into incidents(link,onset,resolved,seq,published)
                    values(?,?,?,?,?) on conflict(seq) do update set resolved=excluded.resolved
                    where not exists(select 1 from outages o where o.link=incidents.link and o.onset=incidents.onset)''',
                                  (link, onset, resolved, seq, onset))


def jobs_with_deadline(common):
    # Bound the entire query, including a server that trickles response bytes.
    result = subprocess.run([sys.executable, __file__, '--jobs', common],
                            capture_output=True, check=True, timeout=6)
    return json.loads(result.stdout)


def monitor(events, now, common, notifier):
    db = events.db
    complete = True
    since = history.fault_since(now, active) if os.environ.get('MEDIA_HISTORY_WATCH') == '1' else None
    try:
        faults, published, onsets = pipeline(ROOT, now)
        replay_resolved(events, ROOT, now)
    except Exception:
        faults, published, onsets, complete = {"ledger"}, {}, {}, False
    if since is history.PENDING:
        if db.execute("select 1 from incidents where link='media-history-watch' and resolved is null").fetchone():
            faults.add('media-history-watch')
    elif since is not None:
        # One incident across alert, stale and unreadable results. Seed it
        # before publication without moving an existing incident forward.
        faults.add("media-history-watch")
        events.faults(since, {"media-history-watch"}, {}, complete=False)
    try:
        if outages.collect(db, now):
            faults.add("journal-gap")
    except Exception:
        faults.add("service-journal")
        complete = False
    last, = db.execute('select max(at) from samples').fetchone()
    if last and not 0 < now - last <= 180:
        faults.add('monitor-gap')
    for timer in ('media-pipeline.timer', 'media-pipeline-supervisor.timer', 'media-reliability.timer'):
        try:
            if not active(timer):
                faults.add('timer' if timer == 'media-pipeline.timer' else timer)
        except (OSError, subprocess.SubprocessError):
            faults.add('systemd')
    try:
        jobs = jobs_with_deadline(common)
        source = sqlite3.connect('file:/var/lib/scryer/scryer.db?mode=ro', uri=True, timeout=2)
        with db:
            failures = refresh.observe(db, source, jobs, now)
        faults.update(f'refresh:{library}:{cause}' for library, cause in failures)
    except Exception:
        faults.add('refresh-unknown')
        complete = False
    events.faults(now, faults, published, onsets=onsets, complete=False)
    outages.deliver(events, int(time.time()), notifier)
    try:
        poll(events, now)
    except Exception:
        faults.add('subscriber-unavailable')
    day = now // DAY * DAY
    try:
        if not collect_request(db, day, now) and now - day >= 900:
            faults.add('daily-request')
    except Exception:
        faults.add('invalid-request-proof')
    # Existing worker publications take precedence. Reserve before send so a
    # timeout or restart cannot cause an unbounded retry loop.
    events.faults(now, faults, published, onsets=onsets, complete=complete)
    for link, onset in db.execute('''select link,onset from incidents where resolved is null
            and seq is null and not exists(select 1 from outages o
                where o.link=incidents.link and o.onset=incidents.onset) order by onset''').fetchall():
        if link in faults and events.reserve('publish:' + link, now):
            sending = int(time.time())
            seq = notifier.send('unzen media: ' + link, f'Fault since {onset} UTC epoch. Inspect media-reliability and media-pipeline journals.')
            if seq:
                events.faults(sending, {link}, {link: seq}, complete=False)
            break
    breaches = events.breaches(now)
    faults.update('receipt-overdue:' + link for link in breaches)
    faults.update(link for link, in db.execute('select link from outages where restart is null'))
    # An unfinished check is not a healthy sample or a new incident.
    if since is history.PENDING:
        faults.add('media-history-watch-pending')
    clean = events.sample(now, faults)
    print(json.dumps(dict(at=now, problems=sorted(faults), clean_days=clean)), flush=True)
    # A recorded breach or an unprovable historical publication blocks the
    # clean-day counter. Neither means that this collection run crashed.
    return bool(faults & {'service-journal', 'subscriber-unavailable', 'ledger', 'systemd', 'refresh-unknown'})


if __name__ == '__main__':
    if sys.argv[1] == '--jobs':
        api = runpy.run_path(sys.argv[2])['Scryer'].saved()
        print(json.dumps(api.graphql('{jobs{key schedule{nextRunAt}}}')['jobs']))
        sys.exit(0)
    events = Evidence(sqlite3.connect('/var/lib/media-reliability/evidence.db'))
    notifier = runpy.run_path(sys.argv[2])['Notifier'](sys.argv[3], 'media-reliability', 6)
    sys.exit(int(monitor(events, int(time.time()), sys.argv[1], notifier)))
