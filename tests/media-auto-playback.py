#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Monitored movie to direct playback, only in the disposable import VM."""
from contextlib import ExitStack, closing
import http.client
import json
import os
from pathlib import Path
import socket
import sqlite3
import tempfile
import time
from urllib.parse import parse_qs, urlsplit

import daily


class Indexer(daily.Manifest):
    def do_GET(self):
        if self.path == self.server.path:
            self.server.fetches.append(self.path)
            return super().do_GET()
        params = parse_qs(urlsplit(self.path).query)
        if params.get('t') == ['caps']:
            body = '''<caps><searching><search available="yes" supportedParams="q"/>
            <movie-search available="yes" supportedParams="q"/></searching>
            <categories><category id="2000" name="Movies"/></categories></caps>'''
        else:
            # Never expose the release on the RSS feed or during setup.
            name = "Other.Movie"
            path = "/other.nzb"
            if self.server.ready and params.get('q') == ['Unzen Signals']:
                self.server.searches.append(params['q'])
                name = "Unzen.Signals"
                path = self.server.path
            url = f"http://{daily.HOST}:{self.server.server_port}{path}"
            item = f'''<item><title>{name}.2026.1080p.WEB-DL.DDP5.1.H264-TEST</title>
                <guid>{name}</guid><link>{url}</link>
                <pubDate>Tue, 03 Nov 2026 12:00:00 GMT</pubDate>
                <enclosure url="{url}" length="5242880000" type="application/x-nzb"/>
                <newznab:attr name="category" value="2040"/><newznab:attr name="size" value="5242880000"/>
                </item>'''
            body = f'''<rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/">
                <channel><title>Fixture</title>{item}</channel></rss>'''
        self.send_response(200)
        self.send_header('Content-Type', 'application/xml')
        self.end_headers()
        self.wfile.write(body.encode())


class Recorder(daily.BaseHTTPRequestHandler):
    """Count submissions before forwarding, including rejected or repeated ones."""
    def log_message(self, *args):
        pass

    def do_GET(self):
        mode = parse_qs(urlsplit(self.path).query).get('mode', [''])[0]
        data = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        if mode.startswith('add') or self.command == 'POST':
            self.server.posts.append((mode, data))
        with closing(http.client.HTTPConnection(daily.HOST, self.server.target, timeout=15)) as client:
            headers = {"Content-Type": self.headers.get("Content-Type", "application/octet-stream")}
            client.request(self.command, self.path, data, headers)
            response = client.getresponse()
            payload = response.read()
            if mode == 'addfile':
                self.server.results.append(json.loads(payload))
            self.send_response(response.status)
            self.send_header('Content-Type', response.getheader('Content-Type', 'application/json'))
            self.end_headers()
            self.wfile.write(payload)

    do_POST = do_GET


def drill(root, stack):
    movies = root / 'movies'
    movies.mkdir()
    downloads = root / 'downloads'
    downloads.mkdir()
    fixture = daily.generate(root)
    expected = fixture.read_bytes()
    source = daily.Source(fixture)
    news = stack.enter_context(daily.serving(source))
    index = daily.ThreadingHTTPServer((daily.HOST, 0), Indexer)
    index.path, index.payload = '/file.nzb', source.nzb.encode()
    index.ready, index.searches, index.fetches = False, [], []
    port = stack.enter_context(daily.serving(index))
    proxy = daily.ThreadingHTTPServer((daily.HOST, 0), Recorder)
    proxy.target, key = daily.setup_downloader(stack, root, news)
    proxy.posts, proxy.results = [], []
    downloader = stack.enter_context(daily.serving(proxy))
    worker = stack.enter_context(ExitStack())
    query, mutate, library, folder = daily.setup_scryer(worker, root, movies, downloader, key)
    config = [dict(key='base_url', stringValue=f'http://{daily.HOST}:{port}'), dict(key='api_key', secretValue='fixture')]
    provider = mutate('createIndexerConfig', 'CreateIndexerConfigInput', dict(name='Fixture', providerType='newznab',
                      isEnabled=True, config=config, enableInteractiveSearch=True, enableAutoSearch=True), 'id')['id']
    print(query('{acquisitionSettings{enabled walkIntervalSeconds pollIntervalSeconds}}'))
    index.ready = True
    start = time.monotonic()
    title = mutate('addTitle', 'AddTitleInput', dict(name='Unzen Signals', year=2026, libraryId=library,
                   facet='MOVIE', monitored=True, tags=[], options=dict(rootFolderId=folder)), 'title{id monitored}')['title']
    assert title['monitored']
    print('monitored', title)
    db = stack.enter_context(closing(sqlite3.connect(f'file:{root}/scryer/scryer.db?mode=ro', uri=True)))
    for tick in range(405):
        files = query('query($id:ID!){title(id:$id){mediaFiles{filePath}}}', {'id': title['id']})['title']['mediaFiles']
        if tick % 30 == 0 or files:
            print('elapsed', round(time.monotonic() - start), 'searches', index.searches, 'adds', len(proxy.posts),
                  'wanted', db.execute('SELECT status,last_search_at FROM wanted_items').fetchall(),
                  'coverage', db.execute('SELECT scope_key,indexer_id FROM scope_indexer_coverage').fetchall())
        if files:
            break
        time.sleep(1)
    [media] = files
    imported = Path(media['filePath']).resolve(strict=True)
    assert imported.is_relative_to(movies) and imported.read_bytes() == expected
    assert source.served and index.searches and index.fetches == [index.path]
    [record] = query('{importHistory{sourcePath destPath titleId status}}')['importHistory']
    print('import', record)
    assert record['titleId'] == title['id'] and record['status'] == 'COMPLETED'
    assert Path(record['sourcePath']).resolve().is_relative_to(downloads) and record['destPath'] == str(imported)
    jellyfin = daily.setup_jellyfin(stack, root, movies)
    jellyfin('/Library/Refresh', {})
    for _ in range(50):
        items = jellyfin('/Items?Recursive=true&IncludeItemTypes=Movie&Fields=Path')['Items']
        if len(items) == 1 and items[0]['Path'] == str(imported):
            break
        time.sleep(1)
    [item] = items
    assert item['Path'] == str(imported)
    print('playback', daily.playback_proof(expected, jellyfin(f"/Videos/{item['Id']}/stream?Static=true", raw=True)))
    worker.close()
    [(mode, data)] = proxy.posts
    assert mode == 'addfile' and index.payload in data
    [result] = proxy.results
    [job] = result['nzo_ids']
    assert result['status'] and job
    print('one NZBFAST grab', job, 'provider', provider)


if not __debug__ or not Path('/etc/import-drill-vm').exists():
    raise RuntimeError('requires disposable test VM with assertions enabled')
assert Path('/run/netns/vpn').samefile('/proc/self/ns/net') and socket.if_nameindex() == [(1, 'lo')]
with tempfile.TemporaryDirectory(dir='/var/lib') as tmp, ExitStack() as stack:
    os.environ['TMPDIR'] = tmp
    drill(Path(tmp), stack)
assert not Path(tmp).exists()
print('fixture removed')
