"""A scheduler restart may advance nextRunAt without running the job."""
from datetime import datetime
from refresh_run import STATUS_SQL


KEYS = {facet: 'background_library_refresh_' + name for facet, name in
        [('movie', 'movies'), ('series', 'series'), ('anime', 'anime')]}


def failure(error):
    for text, reason in [('401', 'auth-401'), ('530', 'gateway-530'),
                         ('not a directory', 'path'), ('rate limited', 'rate-limit'),
                         ('enrollment', 'enrollment')]:
        if text in (error or ''):
            return reason
    return 'failed'


def observe(ledger, source, jobs, now):
    ledger.execute('''create table if not exists deadlines(
        library text primary key, due integer, advertised integer, started integer, status text)''')
    advertised = {job['key'].lower(): int(datetime.fromisoformat(job['schedule']['nextRunAt']).timestamp())
                  for job in jobs if job['key'].lower() in KEYS.values()}
    libraries = source.execute('select id,facet from libraries').fetchall()
    if {facet for _, facet in libraries} != KEYS.keys():
        raise ValueError('incomplete library list')
    faults = set()
    for library, facet in libraries:
        key = KEYS[facet]
        upcoming = advertised[key]
        row = ledger.execute('select due from deadlines where library=?', (library,)).fetchone()
        due = min(row[0], upcoming) if row else upcoming
        run = source.execute(f'''select unixepoch(created_at),{STATUS_SQL},error_text from workflow_operations
            where operation_type=? and trigger_source in ('scheduled_startup','scheduled_interval')
            order by created_at desc limit 1''', (key + ':' + library,)).fetchone()
        started, status, error = run or (None, 'unobserved', None)
        if run and started > now:
            raise ValueError('future run')
        if status == 'failed':
            faults.add((library, failure(error)))
        elif run and status != 'completed' and now - started >= 600:
            faults.add((library, 'stuck'))
        if run and started >= due - 1 and upcoming > started + 1:
            due = upcoming
        if now >= due + 300:
            faults.add((library, 'overdue'))
        ledger.execute('insert or replace into deadlines values(?,?,?,?,?)',
                       (library, due, upcoming, started, status))
    return faults
