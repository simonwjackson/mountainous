"""python3 modules/media/custody/_tests/media-custody-display-plugin.py /path/to/CustodyShows.dll"""
from contextlib import contextmanager
import hashlib
import http.client
import json
from pathlib import Path
import runpy
import sys
from uuid import UUID

ROOT = Path('/srv/range/media/tv')
ACTIVE = Path('/probe/persistent/manifest.json')


def verify(client, process, a, b):
    fixture = runpy.run_path('media-custody-display.py')
    fixture['fixture'].__globals__['ROOT'] = ROOT
    tool = runpy.run_path('proof.py')
    admin, _ = client.setup(process)
    get = client.api
    assert any(p['Name'] == 'Custody Shows' and p['Status'] == 'Active' for p in get('/Plugins'))
    viewer, user = runpy.run_path('media-custody-visibility.py')['viewer'](client, 'ordinary', {})
    files, ids = fixture['fixture'](client, a, True)
    for uid in (admin, user):
        client.history(ids[6], uid, dict(ItemId=ids[6], PlayCount=2, PlaybackPositionTicks=500000000, Played=False))
    before = fixture['history']()
    assert len(before) == 4
    series, = get('/Items?Recursive=true&IncludeItemTypes=Series')['Items']
    meta = [get('/Items/' + key) for key in ids[:6]]
    pairs = tuple(tool['Pair'](i+4, ids[i], ids[i+3], str(files[i]), str(files[i+3]), f'999993{i+4}',
                               f'Show {i+4}', meta[i]['RunTimeTicks'], meta[i+3]['RunTimeTicks'],
                               hashlib.sha256(files[i+3].read_bytes()).hexdigest()) for i in range(3))
    review = tool['Review'](series['ServerId'], admin, series['Id'], meta[0]['SeriesId'], meta[3]['SeriesId'],
                            '9999921', pairs)
    base = f'/Shows/{review.displayed}/Episodes?userId={admin}'
    entries = [dict(Old=str(UUID(ids[i])), New=str(UUID(ids[i+1])), Legacy=str(files[i]), Replacement=str(files[i+1]),
                    Bytes=files[i+1].stat().st_size, Season=18, Number=n) for n, i in enumerate(range(7, len(ids), 2), 10)]
    entries[0]['Alternate'] = dict(Tvdb='888810', Name='Other 10', Ticks=get('/Items/' + ids[7])['RunTimeTicks'],
                                   MissingScryerBinding=True)
    baseline = dict(Version=1, Server=review.server, Admin=str(UUID(admin)), Series=str(UUID(review.displayed)),
                    Episodes=entries)

    @contextmanager
    def stream(path):
        conn = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
        try:
            conn.request('GET', path, headers={'Authorization': client.authorization})
            with conn.getresponse() as response:
                yield response
        finally:
            conn.close()

    def write(data):
        ACTIVE.write_text(json.dumps(data))
        ACTIVE.chmod(0o600)

    def check(hidden):
        result = get(base)
        assert result['TotalRecordCount'] == len(ids) - len(hidden), result['TotalRecordCount']
        assert {r['Id'] for r in result['Items']} == set(ids) - hidden

    old = set(ids[7::2])
    check(set())
    write(baseline)
    check(old)
    digest, _ = tool['inspect'](get, stream, fixture['DB'], ROOT, review)
    approved = tool['export_digest'](digest, baseline)
    updated = tool['export'](get, stream, fixture['DB'], review, baseline, approved)
    assert updated['Episodes'][:173] == entries and len(entries) == 173
    check(old)
    write(updated)
    check(old | set(ids[:3]))
    assert viewer.api(base.replace(admin, user))['TotalRecordCount'] == len(ids)
    assert get('/Items?Recursive=true&IncludeItemTypes=Episode')['TotalRecordCount'] == len(ids)
    assert get(base + '&startIndex=1&limit=1')['TotalRecordCount'] == 177
    legacy = ROOT / fixture['TITLE']
    legacy.mkdir()
    check(set())
    legacy.rmdir()
    files[3].rename(ROOT / 'hidden')
    check(set())
    (ROOT / 'hidden').rename(files[3])
    check(old | set(ids[:3]))
    last = updated['Episodes'][-1]
    proof = last['DisplayOnly']
    for bad in (dict(last, DisplayOnly=dict(proof, ScryerBinding='valid')),
                dict(last, Alternate=dict(Tvdb=proof['Tvdb'], Name=proof['Name'], Ticks=proof['Ticks'],
                                         MissingScryerBinding=False)),
                dict(last, DisplayOnly=dict(proof, Ticks=1)), updated['Episodes'][-2]):
        write(dict(updated, Episodes=updated['Episodes'][:-1] + [bad]))
        check(set())
    write(dict(updated, Version=1))
    check(set())
    write(baseline)
    check(old)
    ACTIVE.unlink()
    check(set())
    assert fixture['history']() == before
    print('PASS: 353 -> v1 180 -> v2 177, control 353, malformed and media loss 353, rollback 180, history intact')


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](
        __file__, [tests / 'media-custody-display.py', tests / 'media-custody-visibility.py',
                   (tests.parent / 'media-custody-display.py', 'proof.py')], shows=Path(sys.argv[1]), timeout=220)
