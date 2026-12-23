"""python3 modules/media/custody/_tests/media-custody-display.py with Jellyfin 10.11.6 in PATH."""
from contextlib import contextmanager
from dataclasses import replace
import hashlib
import http.client
from pathlib import Path
import runpy
import shutil
import sqlite3
import subprocess
import time
from urllib.parse import quote
from uuid import uuid4


ROOT = Path('/probe/tv')
DB = Path('/probe/data/data/jellyfin.db')
TITLE = "It's Always Sunny in Philadelphia"


def fixture(client, source, extended=False):
    legacy, owner = ROOT / TITLE, ROOT / 'simon' / TITLE
    files = []
    for folder in (legacy, owner):
        season = folder / 'Season 18'
        season.mkdir(parents=True)
        (folder / 'tvshow.nfo').write_text(
            f'<tvshow><title>{TITLE}</title><uniqueid type="tvdb">9999921</uniqueid></tvshow>')
        if folder == legacy:
            shutil.copyfile(folder / 'tvshow.nfo', season / 'tvshow.nfo')
        for n in range(4, 7 if folder == legacy else 8):
            file = season / f'Sunny S18E0{n}.mp4'
            files.append(file)
            subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-i', source, '-t', str(590+n+(folder == owner and not extended)),
                            '-c', 'copy', file], timeout=10, check=True)
            file.with_suffix('.nfo').write_text(
                f'<episodedetails><title>Show {n}</title><uniqueid type="tvdb">999993{n}</uniqueid></episodedetails>')
    extra = []
    if extended:
        for n in range(10, 183):
            for folder in (legacy, owner):
                file = folder / 'Season 18' / f'Sunny S18E{n:03}.mp4'
                file.hardlink_to(files[6])
                file.with_suffix('.nfo').write_text(
                    f'<episodedetails><title>Other {n}</title><uniqueid type="tvdb">8888{n}</uniqueid></episodedetails>')
                extra.append(file)
    location = quote(str(legacy))
    client.api(f'/Library/VirtualFolders?name=Both&collectionType=tvshows&paths={location}&paths={owner.parent}'
               '&refreshLibrary=false', dict(LibraryOptions=dict(EnableRealtimeMonitor=False,
                                                                 EnableAutomaticSeriesGrouping=True)))
    deadline = time.monotonic() + 165 if extended else None
    client.scan(len(files + extra), deadline=deadline)
    rows = client.scan(len(files + extra), deadline=deadline)
    conn = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        conn.request('DELETE', f'/Library/VirtualFolders/Paths?name=Both&path={location}&refreshLibrary=false',
                     headers={'Authorization': client.authorization})
        assert conn.getresponse().status == 204
    finally:
        conn.close()
    legacy.rename(ROOT / 'retired')
    return files + extra, [rows[str(f)] for f in files + extra]


def history():
    with sqlite3.connect(DB.as_uri() + '?mode=ro', uri=True) as db:
        return db.execute('SELECT * FROM UserData ORDER BY rowid').fetchall()


def verify(client, process, a, b):
    tool = runpy.run_path('media-custody-display.py')
    admin, viewer = client.setup(process)
    files, ids = fixture(client, a)
    for uid in (admin, viewer):
        for i, key in enumerate(ids, 1):
            client.history(key, uid, dict(ItemId=key, PlayCount=i, PlaybackPositionTicks=i*500000000, Played=False))
    before = history()
    assert len(before) == 28
    get = client.api
    series, = get('/Items?Recursive=true&IncludeItemTypes=Series')['Items']
    meta = [get('/Items/' + key) for key in ids]
    pairs = tuple(tool['Pair'](i+4, ids[i], ids[i+3], str(files[i]), str(files[i+3]), f'999993{i+4}',
                               f'Show {i+4}', meta[i]['RunTimeTicks'], meta[i+3]['RunTimeTicks'],
                               hashlib.sha256(files[i+3].read_bytes()).hexdigest()) for i in range(3))
    assert all(p.old_ticks != p.new_ticks for p in pairs)
    review = tool['Review'](series['ServerId'], admin, series['Id'], meta[0]['SeriesId'], meta[3]['SeriesId'],
                            '9999921', pairs)

    @contextmanager
    def stream(path):
        conn = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
        try:
            conn.request('GET', path, headers={'Authorization': client.authorization})
            with conn.getresponse() as response:
                yield response
        finally:
            conn.close()

    digest, result = tool['inspect'](get, stream, DB, ROOT, review)
    assert result['TotalRecordCount'] == 7
    expected = [r for r in result['Items'] if r['Id'] not in ids[:3]]

    def preview(api=get, video=stream, plan=review, approval=digest, db=DB, **page):
        return tool['preview'](api, video, db, ROOT, plan, approval, **page)

    assert preview()['Items'] == expected and len(expected) == 4
    assert preview(start=1, limit=2) == dict(result, Items=expected[1:3], StartIndex=1, TotalRecordCount=4)

    def refuse(**kwargs):
        try:
            preview(**kwargs)
        except (ValueError, FileNotFoundError):
            return
        raise AssertionError('unsafe preview')

    refuse(approval='')
    refuse(plan=replace(review, admin=viewer))
    refuse(plan=replace(review, pairs=pairs[:2]))
    refuse(plan=replace(review, series_tvdb='111'))
    refuse(plan=replace(review, pairs=(replace(pairs[0], new=ids[4]), *pairs[1:])))
    refuse(video=lambda path: stream(path.replace(ids[3], ids[4])))

    def altered(change):
        def api(path):
            value = get(path)
            if path.startswith('/Shows/'):
                change(value['Items'])
                value['TotalRecordCount'] = len(value['Items'])
            return value
        return api

    def compete(rows):
        target = next(r for r in rows if r['Id'] == ids[3])
        rows.append(dict(target, Id=uuid4().hex))

    refuse(api=altered(compete))
    refuse(api=altered(lambda rows: rows.remove(next(r for r in rows if r['Id'] == ids[3]))))
    refuse(api=altered(lambda rows: next(r for r in rows if r['Id'] == ids[4]).update(Name='wrong')))
    # Change only an offline fixture copy. Neither a hidden competitor nor
    # a single missing history row is visible through the GET adapter.
    copy = Path('/probe/copied.db')
    with sqlite3.connect(DB.as_uri() + '?mode=ro', uri=True) as source, sqlite3.connect(copy) as db:
        source.backup(db)
        assert preview(db=copy)['Items'] == expected
        db.execute('UPDATE BaseItems SET IndexNumber=4 WHERE IndexNumber=7 AND ParentIndexNumber=18')
        db.commit()
        refuse(db=copy)
        source.backup(db)
        db.execute('DELETE FROM UserData WHERE rowid=(SELECT min(rowid) FROM UserData WHERE ItemId=?)',
                   (tool['db_id'](ids[0]),))
        db.commit()
        refuse(db=copy)

    retired = ROOT / 'retired'
    legacy = ROOT / TITLE

    def reappear(path):
        if retired.exists():
            retired.rename(legacy)
        return stream(path)

    refuse(video=reappear)
    refuse()
    legacy.rename(retired)
    real = files[3]
    hidden = real.rename(real.with_suffix('.hidden'))
    refuse()
    real.symlink_to(hidden)
    refuse()
    real.unlink()
    shutil.copyfile(hidden, real)  # same size and bytes, different inode
    refuse()
    assert history() == before
    print('PASS: reviewed 7 -> 4, paging, ambiguity, scope, renewed stream and file proof, 28 history rows intact')


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](
        __file__, [tests.parent / 'media-custody-display.py'])
