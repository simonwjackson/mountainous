#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Native acquisition walk in a fresh namespace on aka.

Use the signed portable binary first on PATH and a private TMPDIR:
  timeout 410 unshare -Urn sh -c 'ip link set lo up; python3 modules/media/scryer/_tests/media-scryer-background.py'
Add --wake to exercise resumeWantedItem instead of waiting for the default walk.
Use --movies for missing movies and resume; --movie-offers for AUTOMATIC and RSS.
Use --protect for fresh searches or --recovery for retained standby and alternate packs.
Use --routing for a separate inherited / library override / inherited drill.
SQL only seeds synthetic metadata/history in the new instance. The worker owns
fingerprints, search, arbitration, dispatch and all post-seed state transitions.
"""
from contextlib import ExitStack, closing
from pathlib import Path
import os
import shutil
import socket
import sqlite3
import sys
import tempfile
import time
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / 'modules/media/reliability/media-reliability'))
import daily


OFFICIAL = '/nix/store/k9d6hb7dn2lys8bpjq6q7a20p8iv0lav-scryer-0.21.15/bin/scryer'


class Provider(daily.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        self.server.adds.append((parse_qs(urlsplit(self.path).query), data))
        self.reply('{"status":true,"nzo_ids":["fixture-id-%d"]}' % len(self.server.adds), 'application/json')

    def reply(self, body, mime='application/xml'):
        self.send_response(200)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body.encode())

    def do_GET(self):
        params = parse_qs(urlsplit(self.path).query)
        port = self.server.server_port
        if 'mode' in params:
            return self.reply('{"queue":{"slots":[]},"history":{"slots":[]}}', 'application/json')
        if self.path.startswith('/file.nzb'):
            return self.reply(self.server.nzb, 'application/x-nzb')
        if self.server.movie and params.get('t') == ['caps']:
            return self.reply('''<caps><searching><search available="yes" supportedParams="q"/>
            <movie-search available="yes" supportedParams="q"/></searching>
            <categories><category id="2000" name="Movies"/></categories></caps>''')
        if params.get('t') == ['caps']:
            return self.reply('''<caps><searching><search available="yes" supportedParams="q"/>
            <tv-search available="yes" supportedParams="q,season,ep"/></searching>
            <categories><category id="5000" name="TV"/></categories></caps>''')
        if 'q' in params:
            self.server.searches.append(params)
        name = 'Other.Movie'
        if hasattr(self.server, 'rss') and params.get('t') == ['movie'] and 'q' not in params:
            name = self.server.rss.pop('offer', name)
        if isinstance(self.server.offer, str) and 'q' in params:
            if not self.server.movie or params['q'] == ['Unzen Signals']:
                name = self.server.offer
        elif self.server.offer is True and params.get('ep') == ['3']:
            name = 'Unzen.Signals.S01E03'
        size = 8589934592 if name.endswith(('.S01', '.Series', 'E01-E03', '.COMPLETE', 'S02')) else 2147483648
        self.reply(f'''<rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/">
            <channel><title>Fixture</title><item><title>{name}.1080p.WEB-DL.DDP5.1.H264-TEST</title>
            <guid>{name}</guid><link>http://127.0.0.1:{port}/file.nzb</link>
            <pubDate>Tue, 03 Nov 2026 12:00:00 GMT</pubDate>
            <enclosure url="http://127.0.0.1:{port}/file.nzb" length="{size}" type="application/x-nzb"/>
            <newznab:attr name="category" value="{2040 if self.server.movie else 5040}"/><newznab:attr name="size" value="{size}"/>
            </item></channel></rss>''')


def drill(stack, root, protection=None):
    movies = root / 'movies'
    movies.mkdir()
    movie = '--movies' in sys.argv or '--movie-offers' in sys.argv
    release = 'Unzen.Signals.2020' if movie else 'Unzen.Signals.' + (protection[1] if protection else 'S01E03')
    file = root / f'{release}.1080p.WEB-DL.DDP5.1.H264-TEST.mkv'
    file.write_bytes(b'fixture')
    source = stack.enter_context(daily.Source(file))
    servers = []
    for i in range(4):
        server = daily.ThreadingHTTPServer((daily.HOST, 0), Provider)
        server.searches, server.adds, server.offer = [], [], False
        stack.enter_context(daily.serving(server))
        server.movie = movie
        server.nzb = source.nzb
        servers.append(server)
    service = stack.enter_context(ExitStack())
    with patch.object(daily.acquisition, 'service', wraps=daily.acquisition.service) as launch:
        query, mutate, library, folder = daily.setup_scryer(service, root, movies, servers[0].server_port, 'fixture')

    def restart():
        service.close()
        args, env = launch.call_args
        service.enter_context(daily.acquisition.service(*args, **env))
        daily.acquisition.await_ready(lambda: query("{__typename}"), "Scryer restart")

    fields = ('enabled sameTierMinDelta pollIntervalSeconds walkIntervalSeconds '
              'longTailBackfillMaxScopesPerCycle longTailReconvergeDays')
    settings = query('{acquisitionSettings{' + fields + '}}')['acquisitionSettings']
    print('Initial', settings)

    def reconverge(days):
        values = dict(settings, longTailReconvergeDays=days)
        assert mutate('updateAcquisitionSettings', 'UpdateAcquisitionSettingsInput', values, fields) == values

    assert settings['enabled'] and settings['longTailReconvergeDays'] == 0
    for i, server in enumerate(servers):
        config = [dict(key='base_url', stringValue=f'http://127.0.0.1:{server.server_port}'),
                  dict(key='api_key', secretValue=f'fixture{i}')]
        values = dict(name=f'Fixture{i}', providerType='newznab', isEnabled=True, config=config,
                      enableInteractiveSearch=True, enableAutoSearch=i < 3)
        server.indexer = mutate('createIndexerConfig', 'CreateIndexerConfigInput', values, 'id')['id']
    db = stack.enter_context(closing(sqlite3.connect(root / 'scryer/scryer.db')))
    if movie:
        from scryer_movie import missing_movie
        return missing_movie(root, query, mutate, library, folder, servers, db, restart, wait, protection[0], file.stem)
    series = root / 'series'
    series.mkdir()
    mutate('updateMediaSettings', 'UpdateMediaSettingsInput', dict(scope='SERIES', libraryPath=str(series)), 'libraryPath')
    [lib] = [x for x in query('{libraries{id facet roots{id}}}')['libraries'] if x['facet'] == 'SERIES']
    title = mutate('addTitle', 'AddTitleInput', dict(name='Unzen Signals', year=2020, libraryId=lib['id'],
                   facet='SERIES', monitored=True, tags=[], options=dict(rootFolderId=lib['roots'][0]['id'])), 'title{id}')['title']['id']
    old = '2020-01-01T00:00:00Z'

    def seed(numbers):
        for n in numbers:
            db.execute("""INSERT INTO episodes(id,title_id,collection_id,episode_type,season_number,
                       episode_number,created_at,air_date) VALUES(?,?,'s','standard','1',?,?,?)""",
                       (f'e{n}', title, n, old, '2020-01-01'))
            db.execute("""INSERT INTO wanted_items(id,title_id,episode_id,media_type,created_at,updated_at)
                       VALUES(?,?,?,'episode',?,?)""", (f'w{n}', title, f'e{n}', old, old))

    def receipts():
        return {(key, provider): (fingerprint, stamp) for key, provider, fingerprint, stamp in db.execute(
            'SELECT scope_key,indexer_id,fingerprint,searched_at FROM scope_indexer_coverage')}

    def states():
        return {key: (status, stamp) for key, status, stamp in db.execute(
            'SELECT id,status,last_search_at FROM wanted_items')}

    def cursor():
        return db.execute('''SELECT v.value_json,v.updated_at FROM settings_values v
            JOIN settings_definitions d ON d.id=v.setting_definition_id
            WHERE d.key_name='acquisition.convergence_resume_after' ''').fetchone()

    def requests():
        return [[p['ep'][0] if 'ep' in p else 'season' if 'season' in p else 'series'
                 for p in server.searches] for server in servers]

    if protection:
        from scryer_routing import entries, protect
        mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=lib['id'], name='Simon Series',
               settings=dict(indexerRouting=entries(servers[3:]))), 'id')
    with db:
        db.execute('UPDATE titles SET created_at=? WHERE id=?', (old, title))  # cold lane
        db.execute("""INSERT INTO collections(id,title_id,collection_type,collection_index,created_at)
                   VALUES('s',?,'season','1',?)""", (title, old))
        if protection:
            seed([1, 2, 3])
            if protection[1] in ('S01-S02', 'Complete.Series'):
                db.execute("""INSERT INTO collections(id,title_id,collection_type,collection_index,created_at)
                           VALUES('s2',?,'season','2',?)""", (title, old))
                db.execute("UPDATE episodes SET collection_id='s2',season_number='2' WHERE id='e3'")
            db.execute("UPDATE wanted_items SET status='completed' WHERE id='w1'")
        elif '--routing' not in sys.argv:
            seed([1, 2, 4])
    if protection:
        return protect(protection[0], query, mutate, servers, db, requests, states, restart, wait, release, file.stem)
    if '--routing' in sys.argv:
        from scryer_routing import routing
        return routing(query, mutate, lib['id'], servers, db, seed, cursor, requests, receipts, states, wait)
    query('mutation{resumeWantedItem(id:"w1"){id}}')
    wait(lambda: len(receipts()) == 15, 30)
    assert all(status == 'wanted' and stamp for status, stamp in states().values())
    assert {provider for key, provider in receipts()} == {server.indexer for server in servers[:3]}
    with db:
        seed([3])
        db.execute("""DELETE FROM scope_indexer_coverage WHERE scope_key IN ('episode:e2','collection:s')
                   AND indexer_id<>?""", (servers[0].indexer,))
        db.execute("UPDATE scope_indexer_coverage SET searched_at=? WHERE scope_key IN ('episode:e2','collection:s')",
                   (old,))
        db.execute("UPDATE wanted_items SET last_search_at=CASE WHEN id IN ('w1','w2') THEN ? END", (old,))
        # Age the strategy history too: recent results can be reused for 24 hours without HTTP.
        db.execute('UPDATE indexer_search_runs SET created_at=?', (old,))
    position = cursor()
    print('Cold cursor', position)
    assert position and position[0] == '"episode:e4"'
    initial = receipts()
    assert len(initial) == 11 and states()['w3'] == states()['w4'] == ('wanted', None)
    for server in servers:
        server.searches.clear()
    servers[1].offer = True
    wake = '--wake' in sys.argv
    if wake:
        query('mutation{resumeWantedItem(id:"w4"){id}}')
    wait(lambda: states()['w3'][0] == 'grabbed', 30 if wake else 345)
    filled = receipts()
    print('0 days', states(), 'requests', requests())
    assert requests() == [['3'], ['season', '2', '3'], ['season', '2', '3'], []]
    assert cursor() == position  # unchanged position is not rewritten, even after a full walk
    assert len(filled) == 18 and initial.items() <= filled.items()
    assert states()['w1'] == ('wanted', old) and states()['w4'] == ('wanted', None)
    assert states()['w2'][1] not in (None, old)
    [submission] = servers[0].adds
    assert submission[0]['mode'] == ['addfile'] and submission[0]['nzbname'] == [file.stem]
    assert source.nzb.encode() in submission[1]
    for server in servers:
        server.searches.clear()
    reconverge(1)
    wait(lambda: all(stamp != old for _, stamp in receipts().values()), 25)
    print('1 day', states(), 'requests', requests())
    assert requests() == [['season', '2'], [], [], []]
    assert {k for k, v in receipts().items() if filled[k] != v} == {
        (key, servers[0].indexer) for key in ('collection:s', 'episode:e2')}
    assert sum(len(s.adds) for s in servers) == 1


def wait(done, seconds):
    for _ in range(4 * seconds):
        if done():
            return
        time.sleep(0.25)
    raise AssertionError('background walk timed out')


if __name__ == '__main__':
    if not __debug__ or socket.gethostname() != 'aka' or socket.if_nameindex() != [(1, 'lo')]:
        raise SystemExit('requires aka in a disposable loopback-only namespace with assertions enabled')
    if shutil.which('scryer') != OFFICIAL:
        raise SystemExit('put ' + OFFICIAL + ' first on PATH')
    with ExitStack() as stack:
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        with patch.dict(os.environ, dict(PATH=os.environ['PATH'], HOME=str(root), TMPDIR=str(root),
                                         TOKIO_WORKER_THREADS='2'), clear=True):
            if '--movie-offers' in sys.argv:
                cases = [(f'{kind}-{mode}', '') for kind in ('rss', 'auto') for mode in ('control', 'pause')]
            elif '--movies' in sys.argv:
                cases = [(s, '') for s in ('control', 'pause', 'covered')]
            elif '--recovery' in sys.argv:
                forms = ('S01E01-E03', 'S01.COMPLETE', 'S01-S02', 'Complete.Series')
                cases = [('standby', 'S01')] + [(s, f) for f in forms for s in ('control', 'pause')]
            elif '--protect' in sys.argv:
                cases = [(s, f) for s in ('control', 'pause', 'off') for f in ('S01E01', 'S01')]
            else:
                cases = []
                drill(stack, root)
            for strategy, suffix in cases:
                with ExitStack() as case:
                    sub = root / (strategy + suffix)
                    sub.mkdir()
                    drill(case, sub, (strategy, suffix))
