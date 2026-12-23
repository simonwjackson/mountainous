"""Commit fault onset and recovery budgets before attempting I/O."""
import json

DAY = 86400


def automatic_proof(result):
    return (result.get('monitored') is True and result.get('importStatus') == 'COMPLETED'
            and all(type(result.get(k)) is int for k in ('searches', 'fetches', 'grabs', 'size'))
            and result['searches'] > 0 and result['fetches'] == result['grabs'] == 1
            and result['size'] > 0 and len(bytes.fromhex(result['sha256'])) == 32
            and all(result.get(k) for k in ('provider', 'item', 'job', 'title')))


class Evidence:
    def __init__(self, db):
        self.db = db
        db.executescript('''
            create table if not exists incidents(
              link text, onset integer, resolved integer, seq text unique, published integer,
              server_time integer, receipt integer, primary key(link,onset));
            create table if not exists service_events(cursor text primary key, boot text, micros integer, link text, kind text);
            create table if not exists outages(link text, onset integer, failure text, restart text, primary key(link,onset));
            create table if not exists journal_progress(id integer primary key, through integer);
            create table if not exists attempts(action text, at integer);
            create table if not exists samples(at integer primary key, faults text);
            create table if not exists requests(day integer primary key, started integer,
              finished integer, proof text);
        ''')

    def reserve(self, action, now):
        with self.db:
            self.db.execute('begin immediate')
            count, last = self.db.execute('select count(*),max(at) from attempts where action=? and at>?',
                                          (action, now - 3600)).fetchone()
            if count >= 2 or (count and now - last < 300):
                return False
            self.db.execute('insert into attempts values(?,?)', (action, now))
            return True

    def faults(self, now, links, publications, *, onsets=None, complete=True):
        with self.db:
            active = dict(self.db.execute('select link,onset from incidents where resolved is null'))
            # A worker can publish during a crash, with the old fault still in
            # its snapshot after systemd has already restarted the service.
            covered = set()
            for link, seq in publications.items():
                stamp = (onsets or {}).get(seq)
                if type(stamp) is not int or not 0 < stamp <= now:
                    continue
                outage = self.db.execute('''select onset from incidents join outages using(link,onset)
                    where link=? and onset<=? and resolved>=?''', (link, stamp, stamp)).fetchone()
                if outage:
                    self.db.execute('''update or ignore incidents set seq=?,published=?
                        where link=? and onset=? and seq is null''', (seq, stamp, link, *outage))
                    covered.add(link)
            links = links - covered
            # A supervisor may have repaired a timer before the first poll.
            for link in publications.keys() - links - covered:
                seq = publications[link]
                stamp = (onsets or {}).get(seq)
                if type(stamp) is int and 0 < stamp <= now:
                    if link in active:
                        self.db.execute('''update or ignore incidents set seq=?,published=?,onset=min(onset,?)
                            where link=? and resolved is null and seq is null''', (seq, stamp, stamp, link))
                    self.db.execute('insert or ignore into incidents(link,onset,resolved,seq,published) values(?,?,?,?,?)',
                                    (link, stamp, now, seq, stamp))
            if complete:
                for link in active.keys() - links:
                    if self.db.execute("select 1 from outages where link=? and restart is null", (link,)).fetchone():
                        continue
                    self.db.execute('update incidents set resolved=? where link=? and resolved is null',
                                    (now, link))
            for link in links:
                if link not in active:
                    self.db.execute('insert into incidents(link,onset) values(?,?)', (link, now))
                if link in publications:
                    seq = publications[link]
                    # External sequences need their own producer timestamp. A
                    # missing stamp keeps the incident open but cannot earn receipt.
                    stamp = now if onsets is None else onsets.get(seq)
                    if type(stamp) is not int or not 0 < stamp <= now:
                        stamp = None
                    self.db.execute("""update or ignore incidents set seq=?, published=?, onset=min(onset,?)
                        where link=? and resolved is null and published is null and (seq is null or seq=?)""",
                                    (seq, stamp, stamp or now, link, seq))

    def pending(self):
        return {seq for seq, in self.db.execute('select seq from incidents where receipt is null and seq is not null')}

    def receive(self, now, messages):
        with self.db:
            for message in messages:
                self.db.execute('''update incidents set server_time=?,receipt=?
                    where seq=? and receipt is null and published is not null and onset<=? and published<=? and ?<=?''',
                                (message['time'], now, message.get('sequence_id'),
                                 message["time"], message["time"], message["time"], now))

    def breaches(self, now):
        return {link for link, in self.db.execute('''select link from incidents
            where coalesce(receipt,?)-onset>900 and (resolved is null or resolved>?)''', (now, now - DAY))}

    def sample(self, now, faults):
        with self.db:
            self.db.execute('insert into samples values(?,?)', (now, json.dumps(sorted(faults))))
        # Only complete UTC days. Neither a quiet monitor nor one green poll
        # can certify an unobserved interval.
        for days in range(7):
            end = (now // DAY - days) * DAY
            start = end - DAY
            request = self.db.execute('''select proof from requests where day=? and started>=?
                and finished between started and ? and proof is not null''', (start, start, end - 1)).fetchone()
            if self.db.execute("select 1 from outages where onset>=? and onset<? limit 1", (start, end)).fetchone():
                return days
            if not request or not automatic_proof(json.loads(request[0])):
                return days
            last = start
            for at, issues in self.db.execute('select * from samples where at>=? and at<? order by at', (start, end)):
                if issues != '[]' or at - last > 180:
                    return days
                last = at
            if end - last > 180:
                return days
        return 7
