"""Probe the merged Shows routes with authenticated users, not just recursive Items."""
import http.client
from pathlib import Path
import runpy
import shutil
import time


def detach(client):
    connection = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        connection.request('DELETE', '/Library/VirtualFolders/Paths?name=Both&path=/probe/before&refreshLibrary=false',
                           headers={'Authorization': client.authorization})
        assert connection.getresponse().status == 204
    finally:
        connection.close()
    folder, = client.api('/Library/VirtualFolders')
    assert folder['Locations'] == ['/probe/after']


def verify(client, process, a, b):
    helpers = runpy.run_path('media-custody-visibility.py')
    admin, _ = client.setup(process)
    viewer, user = helpers['viewer'](client, 'ordinary', {})
    control, unrestricted = helpers['viewer'](client, 'control', {})
    sibling = b.with_name('Local Signals S01E02.mp4')
    shutil.copyfile(b, sibling)
    nfo = a.with_suffix('.nfo')
    nfo.write_text(nfo.read_text().replace('</episodedetails>', '<tag>stale-fixture</tag></episodedetails>'))
    sibling.with_suffix('.nfo').write_text('<episodedetails><title>First followup</title></episodedetails>')
    client.api('/Library/VirtualFolders?name=Both&collectionType=tvshows&paths=/probe/before&paths=/probe/after&refreshLibrary=false',
               dict(LibraryOptions=dict(EnableRealtimeMonitor=False, EnableAutomaticSeriesGrouping=True)))
    # First pass indexes the NFOs. Second pass propagates the series presentation
    # key to both seasons and episodes. No refresh after detaching the old root.
    client.scan(3)
    time.sleep(1)
    rows = client.scan(3)
    old, new, valid = (rows[str(file)] for file in (a, b, sibling))
    keys = {old, new, valid}
    live = {new, valid}
    for uid in (admin, user):
        for i, key in enumerate((old, new, valid), 1):
            client.history(key, uid, dict(ItemId=key, PlayCount=i, PlaybackPositionTicks=i*900000000, Played=False))
    history = helpers['snapshot']()
    assert len(history) == 12
    metadata = {key: client.api('/Items/' + key) for key in keys}
    # Jellyfin merges the listing, not the path-derived backing records.
    shown, = client.api(f'/Items?Recursive=true&IncludeItemTypes=Series&userId={admin}')['Items']
    series = shown['Id']
    assert series in {row['SeriesId'] for row in metadata.values()}
    seasons = {row['SeasonId'] for row in metadata.values()}
    assert len(seasons) == 2
    season, = client.api(f'/Shows/{series}/Seasons?userId={admin}')['Items']
    assert season['Id'] in seasons
    policies = {uid: client.api('/Users/' + uid)['Policy'] for uid in (admin, user)}
    assert policies[admin]['IsAdministrator'] and not policies[user]['IsAdministrator']

    def check(label, filtered):
        for api, uid in ((client, admin), (viewer, user), (control, unrestricted)):
            expected = live if filtered and uid in policies else keys
            episodes = f'/Shows/{series}/Episodes?userId={uid}'
            paths = [f'/Items?Recursive=true&IncludeItemTypes=Episode&userId={uid}', episodes]
            paths.extend(episodes + '&seasonId=' + key for key in seasons)
            for path in paths:
                response = api.api(path)
                found = [row['Id'] for row in response['Items']]
                assert set(found) == expected and len(found) == response['TotalRecordCount'] == len(expected), (label, path, found)
        assert helpers['snapshot']() == history
        print(f'{label}: Items, Shows/Episodes and both season IDs: admin/viewer={2 if filtered else 3}, control=3', flush=True)

    check('merged', False)
    detach(client)
    a.parent.parent.rename('/probe/retired')
    check('detached', False)
    tag = 'stale-fixture'
    check('tag only', False)
    for uid, policy in policies.items():
        client.api('/Users/' + uid + '/Policy', dict(policy, BlockedTags=[*policy['BlockedTags'], tag]))
    check('filtered', True)
    process.terminate()
    process.wait(10)
    with runpy.run_path('media-custody-sunny.py')['server'](client, process.args):
        check('restart', True)
        for uid, policy in policies.items():
            client.api('/Users/' + uid + '/Policy', policy)
        check('undo', False)


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](__file__, [
        tests / 'media-custody-visibility.py', tests / 'media-custody-sunny.py'])
