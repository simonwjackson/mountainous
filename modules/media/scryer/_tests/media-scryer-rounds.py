#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""One searchReleases request, multiple sessions on official 0.21.15.

In a private copy on aka with the signed portable binary first on PATH:
  timeout 60 unshare -Urn sh -ec 'ip link set lo up; python3 modules/media/scryer/_tests/media-scryer-rounds.py'

catalog/release_search.rs:1997-2126 runs the primary query then custom and
selected-language aliases. Each round gets its own UUID (:1630). Interactive
search does not stop after an eligible hit. Alias rounds clear IDs, finalize
separately and contribute listings to the same response. In contrast,
search_client.rs:1907 should_run_fallback_tier adds strategies WITHIN a round.

Here the fresh database, unmonitored title and single caller establish origin.
In an audit compare provider query parameters against configured aliases and
the primary spelling. A match suggests a round, not proof of a shared request.
Neither SearchReleasesInput nor IndexerSearchResultPayload exposes a round or
parent request ID. Do not group by timing, scope, branch or provider sets.
"""
from contextlib import ExitStack, closing
import os
from pathlib import Path
import shutil
import socket
import sqlite3
import sys
import tempfile
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / 'modules/media/reliability/media-reliability'))
import acquisition as daily

OFFICIAL = '/nix/store/k9d6hb7dn2lys8bpjq6q7a20p8iv0lav-scryer-0.21.15/bin/scryer'
PRIMARY = 'Unzen Signals'
ALIAS = 'Signaux Unzen'


class Provider(daily.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        params = parse_qs(urlsplit(self.path).query)
        if params.get('mode') in (['queue'], ['history']):
            body = '{"queue":{"slots":[]},"history":{"slots":[]}}'
        elif params.get('t') == ['caps']:
            body = '''<caps><searching><search available="yes" supportedParams="q"/>
            <movie-search available="yes" supportedParams="q,imdbid"/></searching>
            <categories><category id="2000" name="Movies"/></categories></caps>'''
        else:
            name = params.get('q', [PRIMARY])[0]
            if 'imdbid' in params or 'q' in params:
                self.server.calls.append(params.get('imdbid', [name])[0])
            key = f'{self.server.number}-{int(name == ALIAS)}'
            url = f'http://127.0.0.1:{self.server.server_port}/{key}.nzb'
            item = f'''<item><title>{name.replace(' ', '.')}.2020.1080p.WEB-DL.DDP5.1.H264-TEST{key}</title>
            <guid>{key}</guid><link>{url}</link><pubDate>Tue, 03 Nov 2026 12:00:00 GMT</pubDate>
            <enclosure url="{url}" length="5242880000" type="application/x-nzb"/>
            <newznab:attr name="category" value="2040"/><newznab:attr name="size" value="5242880000"/>
            </item>'''
            if 'imdbid' in params and self.server.empty_ids:
                item = ''
            body = f'''<rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/">
            <channel><title>Fixture</title>{item}</channel></rss>'''
        self.send_response(200)
        self.send_header('Content-Type', 'application/json' if 'mode' in params else 'application/xml')
        self.end_headers()
        self.wfile.write(body.encode())


def drill(stack, root, alias, empty_ids):
    movies = root / 'movies'
    movies.mkdir()
    servers = []
    for n in range(3):
        server = daily.ThreadingHTTPServer((daily.HOST, 0), Provider)
        # One empty provider exercises fallback alongside usable ID hits.
        server.calls, server.number, server.empty_ids = [], n, empty_ids and n == 0
        stack.enter_context(daily.serving(server))
        servers.append(server)
    query, mutate, library, folder = daily.setup_scryer(stack, root, movies, servers[0].server_port, 'fixture')
    options = dict(rootFolderId=folder, searchAliases=[ALIAS] if alias else [])
    title = mutate('addTitle', 'AddTitleInput', dict(name=PRIMARY, year=2020, libraryId=library,
                   facet='MOVIE', monitored=False, tags=[], imdbId='tt1234567', options=options), 'title{id}')['title']['id']
    for server in servers:
        config = [dict(key='base_url', stringValue=f'http://127.0.0.1:{server.server_port}'),
                  dict(key='api_key', secretValue='fixture')]
        server.provider = mutate('createIndexerConfig', 'CreateIndexerConfigInput', dict(name=f'Fixture{server.number}',
            providerType='newznab', isEnabled=True, config=config, enableInteractiveSearch=True, enableAutoSearch=True), 'id')['id']
    with closing(sqlite3.connect(f'file:{root}/scryer/scryer.db?mode=ro', uri=True)) as db:
        assert not db.execute('SELECT 1 FROM indexer_search_runs').fetchall()
        results = query('query($id:ID!){searchReleases(input:{titleId:$id,limit:200}){indexerId title autoDecisionCode}}',
                        dict(id=title))['searchReleases']
        rows = db.execute('''SELECT search_session_id,indexer_id,branch,result_count,completion_state,scope_key
                             FROM indexer_search_runs ORDER BY rowid''').fetchall()
        sessions = list(dict.fromkeys(row[0] for row in rows))
        assert all(sessions) and len(sessions) == 1 + int(alias), rows
        assert {row[4:] for row in rows} == {('complete', title + ':movie:title:-:-:-')}
        assert len(rows) == 3 * len(sessions) + int(empty_ids)
        for server in servers:
            expected = [(sessions[0], 'ids', int(not server.empty_ids))]
            calls = ['001234567']  # Newznab IMDb parameter for tt1234567
            if server.empty_ids:
                expected.append((sessions[0], 'freetext', 1))
                calls.append(PRIMARY)
            if alias:
                expected.append((sessions[1], 'freetext', 1))
                calls.append(ALIAS)
            actual = [(sid, branch, count) for sid, provider, branch, count, _, _ in rows
                      if provider == server.provider]
            assert actual == expected, actual
            assert server.calls == calls, server.calls
            hits = [c for c in results if c['indexerId'] == server.provider]
            assert sorted(c['title'].split('.2020.')[0] for c in hits) == sorted(
                name.replace(' ', '.') for name in ([PRIMARY, ALIAS] if alias else [PRIMARY]))
            assert all(c['autoDecisionCode'] == 'eligible' for c in hits)
        for sid in sessions:
            poll = query('query($id:ID!){interactiveReleaseSearch(id:$id){id}}', dict(id=sid))
            assert poll['interactiveReleaseSearch'] is None
        print('one request, alias:', alias, 'fallback:', empty_ids, 'sessions:', len(sessions),
              'runs:', len(rows), 'decisions:', len(results))


if __name__ == '__main__':
    if not __debug__ or socket.gethostname() != 'aka' or socket.if_nameindex() != [(1, 'lo')]:
        raise SystemExit('requires aka in a disposable loopback-only namespace with assertions enabled')
    if shutil.which('scryer') != OFFICIAL:
        raise SystemExit('put ' + OFFICIAL + ' first on PATH')
    for alias, empty_ids in [(True, False), (True, True), (False, False)]:
        with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
            with patch.dict(os.environ, dict(PATH=os.environ['PATH'], HOME=tmp, TMPDIR=tmp,
                                             TOKIO_WORKER_THREADS='2'), clear=True):
                drill(stack, Path(tmp), alias, empty_ids)
