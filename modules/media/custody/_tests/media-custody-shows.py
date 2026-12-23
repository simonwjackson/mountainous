"""Run with python3 modules/media/custody/_tests/media-custody-shows.py /path/to/CustodyShows.dll."""
import http.client
import json
import os
from pathlib import Path
import runpy
import shutil
import sqlite3
import subprocess
import sys
import time
from urllib.parse import quote
import uuid


TV = Path('/srv/range/media/tv')
TITLE = "It's Always Sunny in Philadelphia"
ALT = Path('media-custody-alternate.py')
TRANSITION = Path('media-custody-transition.py')
FILE = Path('/probe/persistent/manifest.json')


def snapshot():
    with sqlite3.connect('file:/probe/data/data/jellyfin.db?mode=ro', uri=True) as db:
        orders = db.execute('SELECT SortOrder FROM PeopleBaseItemMap').fetchall()
        assert (7,) in orders, orders
        tables = ['PeopleBaseItemMap', 'BaseItemImageInfos', 'UserData', 'BaseItems']
        return {table: db.execute(f'SELECT * FROM {table} ORDER BY rowid').fetchall() for table in tables}


def setup(client, source):
    old, new = [root / TITLE / 'Season 01/First S01E01.mp4' for root in (TV, TV / 'family')]
    if ALT.exists():
        new = TV / 'simon' / TITLE / 'Season 01/Renamed S01E01.mp4'
    sibling = new.with_name('First S01E02.mp4')
    files = [old, new, sibling]
    if TRANSITION.exists():
        files.append(old.with_name(sibling.name))
    for file in files:
        file.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, file)
        (file.parent.parent / 'tvshow.nfo').write_text(
            f'<tvshow><title>{TITLE}</title><uniqueid type="tvdb">9999921</uniqueid></tvshow>')
        file.with_suffix('.nfo').write_text(
            f'<episodedetails><title>First</title><uniqueid type="tvdb">999993{file.stem[-1]}</uniqueid>'
            '<actor><name>Fixture Actor</name><role>Guest</role><order>7</order></actor></episodedetails>')
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-i', source, '-frames:v', '1', '-threads', '1',
                    old.with_name(old.stem + '-thumb.jpg')], check=True, timeout=10)
    shutil.copyfile(old.parent.parent / "tvshow.nfo", old.parent / "tvshow.nfo")
    legacy = quote(str(old.parent.parent))
    client.api(f'/Library/VirtualFolders?name=Both&collectionType=tvshows&paths={legacy}&paths={new.parents[2]}&refreshLibrary=false',
               dict(LibraryOptions=dict(EnableRealtimeMonitor=False, EnableAutomaticSeriesGrouping=True)))
    client.scan(len(files))
    time.sleep(1)
    rows = client.scan(len(files))
    conn = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        conn.request('DELETE', f'/Library/VirtualFolders/Paths?name=Both&path={legacy}&refreshLibrary=false',
                     headers={'Authorization': client.authorization})
        assert conn.getresponse().status == 204
    finally:
        conn.close()
    old.parent.parent.rename(TV / 'retired')
    return old, new, [rows[str(f)] for f in files]


def export(client, admin, series, old, new, ids):
    client.api('/Auth/Keys?app=test', {})
    token = client.api('/Auth/Keys')['Items'][0]['AccessToken']
    os.umask(0o077)
    Path('connection').write_text(json.dumps(dict(url='http://127.0.0.1:8096', api_key=token)))
    source, dest = [str(uuid.UUID(key)).upper() for key in ids[:2]]
    records = runpy.run_path('media-custody-history.py')['records']
    audit = dict(stale=[dict(item=source, candidate=dest, path=str(old), savedUserData=records(source),
                             destinationUserData=records(dest))], disk={str(new): new.stat().st_size},
                 files={str(new): dict(valid=True, title='t', id='f', role='primary', jellyfin=[dest], episodes=['e'])},
                 titles={'t': dict(name=TITLE, folder=str(new.parent.parent), facet='series', library='lib', owned=True)},
                 episodes={'e': dict(title='t', files=['f'])})
    Path('audit').write_text(json.dumps(audit))
    args = ['--database', '/probe/data/data/jellyfin.db', '--config', 'connection', '--series', series,
            '--audit', 'audit', '--admin', admin, '--item', ids[0]]
    main = runpy.run_path('media-custody-sunny.py')['main']
    if ALT.exists():
        audit['stale'][0]['candidate'] = None
        Path('audit').write_text(json.dumps(audit))
        args = runpy.run_path(str(ALT))['checks'](main, args, client, f'/Shows/{series}/Episodes?userId={admin}', ids, audit, new)
    plan = main(args)
    main(args + ['--manifest', 'reviewed', '--digest', plan['digest']])
    assert token not in Path('reviewed').read_text()
    return json.loads(Path('reviewed').read_text())


def verify(client, process, a, b):
    admin, _ = client.setup(process)
    assert any(p['Name'] == 'Custody Shows' and p['Status'] == 'Active' for p in client.api('/Plugins'))
    viewer, user = runpy.run_path('media-custody-visibility.py')['viewer'](client, 'ordinary', {})
    old, new, ids = setup(client, a)
    for uid in (admin, user):
        for i, key in enumerate(ids, 1):
            client.history(key, uid, dict(ItemId=key, PlayCount=i, PlaybackPositionTicks=i*900000000, Played=False))
    shown, = client.api(f'/Items?Recursive=true&IncludeItemTypes=Series&userId={admin}')['Items']
    series = shown['Id']
    meta = [client.api('/Items/' + key) for key in ids]
    assert meta[0]['ImageTags'] and meta[0]['People']
    base = f'/Shows/{series}/Episodes?userId={admin}'
    paths = [base, base + '&season=1'] + [base + '&seasonId=' + x for x in {r['SeasonId'] for r in meta}]
    # Android follows the season's physical SeriesId, not the merged show ID.
    assert len({r['SeriesId'] for r in meta}) == 2
    for row in meta:
        sid = row['SeasonId']
        paths.append(f"/Shows/{row['SeriesId']}/Episodes?seasonId={sid}&userId={admin}")
        for prefix in ('/Items', f'/Users/{admin}/Items'):
            paths.append(f'{prefix}?parentId={sid}&userId={admin}&includeItemTypes=Episode&sortBy=SortName')
    all_ids = [r['Id'] for r in client.api(base)['Items']]
    assert sorted(all_ids) == sorted(ids)
    live = [key for key in all_ids if key != ids[0]]
    if TRANSITION.exists():
        before = snapshot()
        runpy.run_path(str(TRANSITION))['transition'](client, admin, series, old, new, ids, FILE)
        assert snapshot() == before
        return
    manifest = export(client, admin, series, old, new, ids)
    before = snapshot()
    assert before['PeopleBaseItemMap'] and len(before['UserData']) == 12
    assert os.statvfs('/run/custody-shows').f_flag & os.ST_RDONLY
    assert os.statvfs('/probe/data/plugins/CustodyShows/CustodyShows.dll').f_flag & os.ST_RDONLY
    pair, = manifest['Episodes']
    for bad in (dict(manifest, Admin=str(uuid.UUID(user))), dict(manifest, Server='wrong'),
                dict(manifest, Episodes=[pair, pair]), dict(manifest, Episodes=[dict(pair, Legacy=str(new))]),
                dict(manifest, Episodes=[dict(pair, Bytes=1)]), dict(manifest, Episodes=[dict(pair, Old=ids[2])])):
        FILE.write_text(json.dumps(bad))
        assert client.api(base)['TotalRecordCount'] == 3
    FILE.write_text('{')
    assert client.api(base)['TotalRecordCount'] == 3
    FILE.write_text(json.dumps(manifest))
    FILE.chmod(0o644)
    assert client.api(base)['TotalRecordCount'] == 3
    FILE.chmod(0o600)
    old.parent.parent.mkdir()
    assert client.api(base)['TotalRecordCount'] == 3
    old.parent.parent.rmdir()
    for path in paths:
        result = client.api(path)
        assert [r['Id'] for r in result['Items']] == live, (path, result['TotalRecordCount'])
        assert result['TotalRecordCount'] == 2
        for offset in range(3):
            page = client.api(f'{path}&startIndex={offset}&limit=1')
            assert [r['Id'] for r in page['Items']] == live[offset:offset+1]
            assert page['TotalRecordCount'] == 2 and page['StartIndex'] == offset
    assert client.api(base.split('?')[0])['TotalRecordCount'] == 2
    connection = json.loads(Path('connection').read_text())
    key_api = runpy.run_path('media-custody-sunny.py')['connect'](connection)
    assert key_api(base)['TotalRecordCount'] == 3
    print('Admin session: 2; API key with admin userId: 3')
    assert viewer.api(base.replace(admin, user))['TotalRecordCount'] == 3
    assert client.api('/Items?Recursive=true&IncludeItemTypes=Episode')['TotalRecordCount'] == 3
    FILE.unlink()
    assert client.api(base)['TotalRecordCount'] == 3
    after = snapshot()
    assert before == after, [table for table in after if before[table] != after[table]]
    print('PASS: scoped Shows, seasons, pages, rollback, unchanged DB')


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    modules = tests.parent
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](__file__, [
        *([tests / TRANSITION] if '--transition' in sys.argv else []),
        *([tests / ALT] if '--alternate' in sys.argv else []),
        tests / 'media-custody-history.py', tests / 'media-custody-visibility.py',
        modules / 'media-custody-sunny.py', modules / 'media-custody-reconcile.py'], shows=Path(sys.argv[1]))
