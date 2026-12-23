"""Offline 10.11.6 test. Run like media-custody-history.py, alongside it."""
import http.client
import json
from pathlib import Path
import runpy
import secrets
import shutil
import sqlite3


def snapshot():
    with sqlite3.connect('file:/probe/data/data/jellyfin.db?mode=ro', uri=True) as db:
        return db.execute('SELECT * FROM UserData ORDER BY ItemId,UserId,CustomDataKey').fetchall()


def viewer(admin, name, policy):
    password = secrets.token_urlsafe(24)
    user = admin.api('/Users/New', dict(Name=name, Password=password))
    admin.api('/Users/' + user['Id'] + '/Policy', dict(user['Policy'], **policy))
    client = type(admin)()
    client.authorization = client.authorization.replace('DeviceId="probe"', f'DeviceId="{name}"')
    auth = client.api('/Users/AuthenticateByName', dict(Username=name, Pw=password))
    client.authorization += ', Token="' + auth['AccessToken'] + '"'
    return client, user['Id']


def play(client, item, info=False):
    httpc = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        url = f'/Items/{item}/PlaybackInfo' if info else f'/Videos/{item}/stream?static=true'
        httpc.request('GET', url, headers={'Authorization': client.authorization})
        response = httpc.getresponse()
        data = response.read()
        if info and response.status == 200:
            return len(json.loads(data).get('MediaSources', []))
        if not info and response.status == 200:
            assert data[4:8] == b'ftyp'
        return response.status
    finally:
        httpc.close()


def check(label, client, keys, visible, playable, *, resume=True):
    items = client.api('/Items?Recursive=true&IncludeItemTypes=Episode')['Items']
    hints = client.api('/Search/Hints?searchTerm=First&IncludeItemTypes=Episode')['SearchHints']
    for rows in (items, hints):
        assert sorted(keys[row['Id']] for row in rows) == sorted(visible), label
    if resume:
        rows = client.api('/UserItems/Resume?IncludeItemTypes=Episode')['Items']
        assert sorted(keys[row['Id']] for row in rows) == sorted(visible), label
    for key, name in keys.items():
        assert play(client, key, info=True) == (1 if name in visible else 404), (label, name)
        assert play(client, key) == (200 if name in playable else 404), (label, name)
    print(f'{label}: visible={sorted(visible)}, streams={sorted(playable)}', flush=True)


def verify(client, process, a, b):
    client.setup(process)
    sibling = a.with_name('Local Signals S01E02.mp4')
    shutil.copyfile(a, sibling)
    nfo = a.with_suffix('.nfo')
    nfo.write_text(nfo.read_text().replace('</episodedetails>', '<tag>stale-fixture</tag></episodedetails>'))
    sibling.with_suffix('.nfo').write_text('<episodedetails><title>First followup</title></episodedetails>')
    for name in ('before', 'after'):
        client.api(f'/Library/VirtualFolders?name={name}&collectionType=tvshows&paths=/probe/{name}&refreshLibrary=false', {})
    rows = client.scan(3)
    old, new, valid = (rows[str(file)] for file in (a, b, sibling))
    keys = {old: 'old', new: 'new', valid: 'sibling'}
    folders = {f['Name']: f['ItemId'] for f in client.api('/Library/VirtualFolders')}
    regular, observer = viewer(client, 'regular', {})
    restricted, _ = viewer(client, 'restricted', dict(EnableAllFolders=False, EnabledFolders=[folders['after']]))
    blocked, tagged = viewer(client, 'blocked', {})
    for user in (observer, tagged):
        for i, key in enumerate(keys, 1):
            client.history(key, user, dict(ItemId=key, PlayCount=i, PlaybackPositionTicks=i*900000000, Played=False))
    policy = client.api('/Users/' + tagged)['Policy']
    client.api('/Users/' + tagged + '/Policy', dict(policy, BlockedTags=['stale-fixture']))
    saved = snapshot()
    assert len(saved) == 12
    all_items = set(keys.values())
    live = {'new', 'sibling'}
    check('before', regular, keys, all_items, all_items)
    a.rename('/probe/retired.mp4')
    check('missing', regular, keys, all_items, live)
    check('library exclusion', restricted, keys, {'new'}, live, resume=False)
    check('episode tag', blocked, keys, live, live)
    check('unfiltered', regular, keys, all_items, live)
    assert 'stale-fixture' in client.api('/Items/' + old)['Tags']
    assert snapshot() == saved
    print('All 12 history records identical, old item still present.')


if __name__ == '__main__':
    runpy.run_path(str(Path(__file__).with_name('media-custody-history.py')))['sandbox'](__file__)
