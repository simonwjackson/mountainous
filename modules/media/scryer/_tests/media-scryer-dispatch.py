#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Official Scryer 0.21.15, disposable loopback-only network namespace on aka.

With the signed portable binary first on PATH, in a private copy on aka:
  timeout 50 unshare -Urn sh -c 'ip link set lo up; python3 modules/media/scryer/_tests/media-scryer-dispatch.py'

Append --counts for independent one-shot searches with synthetic Newznab results.

wanted_views.rs routes a row (or a movie title) to queue_best_release in
catalog/workflow/queueing.rs. That calls search_and_evaluate_subject again.
The separate candidate-token path calls queue_manual_release_for_title;
never use it to simulate automatic dispatch.
"""
from contextlib import ExitStack, closing
from pathlib import Path
import os
import runpy
import shutil
import socket
import sqlite3
import sys
import tempfile
import time
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / 'modules/media/reliability/media-reliability'))
import acquisition as daily


OFFICIAL = '/nix/store/k9d6hb7dn2lys8bpjq6q7a20p8iv0lav-scryer-0.21.15/bin/scryer'


class Indexer(daily.BaseHTTPRequestHandler):
    def do_POST(self):
        self.server.unexpected.append(self.path)
        self.send_error(403)

    def do_GET(self):
        params = parse_qs(urlsplit(self.path).query)
        port = self.server.server_port
        if 'mode' in params and params['mode'][0] in ('queue', 'history'):
            body = '{"queue":{"slots":[]},"history":{"slots":[]}}'
        elif 'mode' in params or urlsplit(self.path).path != '/api':
            return self.do_POST()
        elif params.get('t') == ['caps']:
            body = '''<caps><searching><search available="yes" supportedParams="q"/>
            <movie-search available="yes" supportedParams="q"/></searching>
            <categories><category id="2000" name="Movies"/></categories></caps>'''
        else:
            body = f'''<rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/">
            <channel><title>Fixture</title><item><title>Unzen.Signals.2020.1080p.WEB-DL.DDP5.1.H264-TEST</title>
            <guid>unique-fixture</guid><link>http://127.0.0.1:{port}/file.nzb</link>
            <pubDate>Tue, 03 Nov 2026 12:00:00 GMT</pubDate>
            <enclosure url="http://127.0.0.1:{port}/file.nzb" length="5242880000" type="application/x-nzb"/>
            <newznab:attr name="category" value="2040"/><newznab:attr name="size" value="5242880000"/>
            </item></channel></rss>'''
            if 'q' in params:
                self.server.searches.append(params['q'])
                if hasattr(self.server, 'items'):
                    prefix, item = body.split('<item>')
                    template, suffix = item.split('</item>')
                    body = prefix + ''.join(
                        '<item>' + template.replace('TEST', f'TEST{i}').replace('unique-fixture', f'id{i}')
                        .replace('file.nzb', f'{i}.nzb').replace('Unzen.Signals', name)
                        .replace('1080p.WEB-DL', quality) + '</item>'
                        for i, (name, quality) in enumerate(self.server.items)) + suffix
            if 'q' not in params or not self.server.offer:
                body = body.replace('Unzen.Signals', 'Other.Movie').replace('unique-fixture', 'other')
                body = body.replace('file.nzb', 'other.nzb')
        self.send_response(200)
        self.send_header('Content-Type', 'application/json' if 'mode' in params else 'application/xml')
        self.end_headers()
        self.wfile.write(body.encode())


def counts(root, server, query, title):
    acquisition = runpy.run_path(str(Path(__file__).resolve().parents[4] / 'modules/media/pipeline/media-acquisition.py'))
    good = ('Unzen.Signals', '1080p.WEB-DL')
    bad = ('Unzen.Signals', 'CAM')
    other = ('Other.Movie', '1080p.WEB-DL')
    server.offer = True
    with closing(sqlite3.connect(f'file:{root}/scryer/scryer.db?mode=ro', uri=True)) as db:
        for items, limit, expected in [
            ([bad] * 6, 200, (6, 6, 0)),
            ([bad] * 5 + [other], 200, (6, 5, 0)),
            ([good, other], 200, (2, 1, 1)),
            ([good] * 20 + [bad] * 3 + [other] * 19, 200, (42, 23, 20)),
            ([good] * 51, None, (51, 50, 51)),
            ([good] * 51, 200, (51, 51, 51)),
        ]:
            server.items = items
            before = len(server.searches)
            result = query('query($i:SearchReleasesInput!){searchReleases(input:$i){indexerId source title '
                           'sizeBytes autoDecisionCode autoEligible}}', dict(i=dict(titleId=title, limit=limit)))['searchReleases']
            rid, session, provider, raw, state = db.execute('''SELECT id,search_session_id,indexer_id,
                result_count,completion_state FROM indexer_search_runs ORDER BY rowid DESC LIMIT 1''').fetchone()
            links = db.execute('''SELECT m.search_session_id,s.indexer_id,s.source,c.id,c.title,c.size_bytes
                FROM indexer_search_run_candidate_sources m JOIN indexer_search_candidate_sources s ON s.id=m.source_id
                JOIN indexer_search_candidates c ON c.id=s.candidate_id WHERE m.run_id=?''', (rid,)).fetchall()
            observed = raw, len(result), len(links)
            print('limit', limit, 'declared/api/persisted', observed)
            assert state == 'complete' and observed == expected
            assert sum(c['autoDecisionCode'] == 'quality_blocked' for c in result) == items.count(bad)
            sources = [dict(session=sid, indexerId=pid, source=name, candidateId=cid, title=t, sizeBytes=size)
                       for sid, pid, name, cid, t, size in links]
            run = dict(id=rid, session=session, count=raw, sources=sources)
            receipts = {'Fixture': dict(indexerId=provider, results=raw, runs=[run])}
            try:
                decision = acquisition['decision'](result, receipts, session)
            except acquisition['EvidenceError']:
                assert observed != (51, 51, 51)
            else:
                assert observed == (51, 51, 51) and decision == (['eligible'], True)
            # A one-shot session is not a pollable interactive search job.
            poll = query('query($id:ID!){interactiveReleaseSearch(id:$id){id}}', dict(id=session))
            assert poll['interactiveReleaseSearch'] is None
            assert len(server.searches) == before + 1 and not server.unexpected


def drill(stack, root):
    movies = root / 'movies'
    movies.mkdir()
    server = daily.ThreadingHTTPServer((daily.HOST, 0), Indexer)
    server.searches, server.unexpected, server.offer = [], [], False
    port = stack.enter_context(daily.serving(server))
    query, mutate, library, folder = daily.setup_scryer(stack, root, movies, port, 'fixture')
    title = mutate('addTitle', 'AddTitleInput', dict(name='Unzen Signals', year=2020, libraryId=library,
                   facet='MOVIE', monitored=True, tags=[], options=dict(rootFolderId=folder)), 'title{id}')['title']['id']
    config = [dict(key='base_url', stringValue=f'http://127.0.0.1:{port}'), dict(key='api_key', secretValue='fixture')]
    mutate('createIndexerConfig', 'CreateIndexerConfigInput', dict(name='Fixture', providerType='newznab',
           isEnabled=True, config=config, enableInteractiveSearch=True, enableAutoSearch=True), 'id')

    if sys.argv[1:] == ['--counts']:
        return counts(root, server, query, title)

    def wanted():
        [row] = query('{wantedItems{items{id titleId}}}')['wantedItems']['items']
        assert row['titleId'] == title
        return row['id']

    def start(**params):
        return mutate('triggerAcquisitionSearch', 'TriggerAcquisitionSearchInput', params, 'id')

    def expect_search(**params):
        before = len(server.searches)
        job = start(**params)
        for _ in range(40):
            result = query('query($id:ID!){acquisitionSearchJob(id:$id){state total processed grabbedCount '
                           'failedCount}}', job)['acquisitionSearchJob']
            if result['state'] != 'RUNNING':
                break
            time.sleep(0.25)
        assert result == dict(state='COMPLETED', total=1, processed=1, grabbedCount=0, failedCount=0), result
        assert server.searches[before:] == [['Unzen Signals']], server.searches
        assert not server.unexpected, server.unexpected
        print(params, 'one fresh search', result)

    # Materialize the scope before offering a candidate. Wanted initially returns a virtual key.
    expect_search(wantedItemId=wanted())
    row = wanted()
    assert row != 'title:' + title, row
    server.offer = True
    before = len(server.searches)
    [candidate] = query('query($id:ID!){searchReleases(input:{titleId:$id}){autoEligible candidateToken title}}',
                        dict(id=title))['searchReleases']
    assert candidate['autoEligible'] and candidate['candidateToken'] and candidate['title'].startswith('Unzen.Signals')
    assert server.searches[before:] == [['Unzen Signals']]
    assert wanted() == row and not server.unexpected
    print('One autoEligible candidate with a signed token for', row)
    server.offer = False  # A repeat search cannot return the observed identity.

    # daily hides GraphQL errors. Verify this specific rejection, not a transport failure.
    request = daily.request

    def rejected(*args):
        response = request(*args)
        [error] = response['errors']
        assert error['extensions']['code'] == 'VALIDATION_ERROR'
        assert 'without Wanted filters' in error['message']
        print(error['message'])
        return response

    with patch.object(daily, 'request', rejected):
        try:
            start(intent='AUTOMATIC', titleId=title, wantedItemId=row)
        except ValueError as error:
            assert str(error) == 'Scryer refused mutation triggerAcquisitionSearch'
        else:
            raise AssertionError('automatic wanted selector accepted')
    assert len(server.searches) == before + 1
    expect_search(wantedItemId=row)
    expect_search(intent='AUTOMATIC', titleId=title)
    assert wanted() == row


if __name__ == '__main__':
    if not __debug__ or socket.gethostname() != 'aka' or socket.if_nameindex() != [(1, 'lo')]:
        raise SystemExit('requires aka in a disposable loopback-only namespace with assertions enabled')
    if shutil.which('scryer') != OFFICIAL:
        raise SystemExit('put ' + OFFICIAL + ' first on PATH')
    with ExitStack() as stack:
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        with patch.dict(os.environ, dict(PATH=os.environ['PATH'], HOME=str(root), TMPDIR=str(root),
                                         TOKIO_WORKER_THREADS='2'), clear=True):
            drill(stack, root)
