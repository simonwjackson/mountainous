"""Systemd service failures that can start and finish between pipeline polls."""
import json
import subprocess

from evidence import DAY

# sd-messages.h; never parse localized text or a process's own log messages.
EXIT = '98e322203f7a4ed290d09fe03c09fe15'
FAILED = 'd9b373ed55a64feb8242e02dbe79a49c'
START_FAILED = 'be02cf6855d2428ba40df7e9d022f03d'
STARTED = '39f53479d3a045ac8e11786248231fbf'
SERVICES = ('transmission', 'nzbfast', 'prowlarr', 'scryer', 'jellyfin', 'media-vpn')
LIMIT = 256


def journal(start, end):
    result = subprocess.run([
        'journalctl', '--no-pager', '--quiet', '--output=json',
        '--output-fields=_PID,UNIT,MESSAGE_ID,EXIT_CODE,EXIT_STATUS',
        f'--since=@{start}', f'--until=@{end}', f'--lines={LIMIT + 1}', '_PID=1',
        *('UNIT=' + unit + '.service' for unit in SERVICES),
        *('MESSAGE_ID=' + mid for mid in (EXIT, FAILED, START_FAILED, STARTED)),
    ], capture_output=True, check=True, timeout=4)
    return [json.loads(line) for line in result.stdout.splitlines()]


def record(db, row, through):
    link = row['UNIT'].removesuffix('.service')
    if row['_PID'] != '1' or link not in SERVICES:
        return
    kind = row['MESSAGE_ID']
    if kind == EXIT and row.get('EXIT_CODE') != 'dumped':
        return
    stamp = int(row['__REALTIME_TIMESTAMP'])
    at = stamp // 1000000
    boot = row['_BOOT_ID']
    cursor = row['__CURSOR']
    if not db.execute('insert or ignore into service_events values(?,?,?,?,?)',
                      (cursor, boot, stamp, link, kind)).rowcount:
        return
    current = db.execute('select onset from outages where link=? and restart is null', (link,)).fetchone()
    if kind == STARTED:
        if current:
            db.execute('update outages set restart=? where link=? and onset=?', (cursor, link, *current))
            db.execute('update incidents set resolved=? where link=? and onset=?', (at, link, *current))
    elif kind in (EXIT, FAILED, START_FAILED) and not current:
        # A pipeline publication can precede this replay. Keep its sequence
        # and publish time while replacing the poll times with manager evidence.
        existing = db.execute('''select onset from incidents where link=? and
            (resolved is null or resolved>=?) and onset<=? order by onset limit 1''', (link, at, through)).fetchone()
        if existing:
            db.execute('update incidents set onset=?,resolved=null where link=? and onset=?',
                       (at, link, *existing))
        else:
            db.execute('insert into incidents(link,onset) values(?,?)', (link, at))
        db.execute('insert into outages(link,onset,failure) values(?,?,?)', (link, at, cursor))


def collect(db, now, read=journal):
    # A short overlap catches boundary entries. The same cursor cannot create
    # another outage, even after a crash. No boot filter: resume across reboot.
    last, = db.execute('select max(through) from journal_progress').fetchone()
    start = max(now - DAY, last - 120 if last else 0)
    rows = read(start, now)
    if len(rows) > LIMIT or (last and now < last):
        raise ValueError('journal overflow or clock regression')
    with db:
        for index, row in enumerate(rows):
            if not start <= int(row['__REALTIME_TIMESTAMP']) // 1000000 <= now:
                raise ValueError('invalid journal timestamp')
            through = next((int(r['__REALTIME_TIMESTAMP']) // 1000000 for r in rows[index + 1:]
                            if r['UNIT'] == row['UNIT'] and r['MESSAGE_ID'] == STARTED and r['_PID'] == '1'), now)
            record(db, row, through)
        db.execute('insert or replace into journal_progress values(1,?)', (now,))
    return bool(last and now - last > DAY)


def deliver(events, now, notifier):
    # Include already recovered services. Use the existing durable publication
    # budget and receipt path, but do not resolve from a healthy poll.
    for link, onset, resolved in events.db.execute('''select link,onset,resolved from outages
            join incidents using(link,onset) where seq is null order by onset limit 16''').fetchall():
        if not events.reserve(f'outage:{link}:{onset}', now):
            continue
        state = f'restarted at {resolved}' if resolved is not None else 'no recorded restart'
        seq = notifier.send('unzen media: ' + link,
                            f'Service failed at {onset}; {state} (UTC epoch). Inspect journalctl -u {link}.')
        if seq:
            with events.db:
                events.db.execute('update incidents set seq=?,published=? where link=? and onset=?',
                                  (seq, now, link, onset))
        break
