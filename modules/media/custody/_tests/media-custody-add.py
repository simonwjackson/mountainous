#!/usr/bin/env -S nix shell nixpkgs#python3 nixpkgs#jellyfin nixpkgs#bubblewrap nixpkgs#ffmpeg --command python3
"""Offline Jellyfin 10.11.6 add notification. One fresh sandbox per case."""
import http.client
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import time


def catalog(client):
    rows = client.api('/Items?Recursive=true&Fields=Path&IncludeItemTypes=Episode,Movie')['Items']
    assert len(rows) == len({row['Path'] for row in rows})
    return {Path(row['Path']): row for row in rows}


def refresh(client):
    task, = [t for t in client.api('/ScheduledTasks') if t['Key'] == 'RefreshLibrary']
    return task['State'], task['LastExecutionResult']['EndTimeUtc']


def play(client, item, target):
    conn = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        conn.request('GET', f'/Videos/{item}/stream?static=true', headers={'Authorization': client.authorization})
        response = conn.getresponse()
        assert response.status == 200 and response.read() == target.read_bytes()
    finally:
        conn.close()
    print(target, 'exact', target.stat().st_size, flush=True)


def switch_root(client):
    root = Path('/probe/after/simon')
    root.mkdir()
    client.api('/Library/VirtualFolders/Paths?refreshLibrary=false',
               dict(Name='after', Path=str(root), PathInfo=dict(Path=str(root))))
    conn = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        conn.request('DELETE', '/Library/VirtualFolders/Paths?name=after&path=/probe/after&refreshLibrary=false',
                     headers={'Authorization': client.authorization})
        assert conn.getresponse().status == 204
    finally:
        conn.close()
    folder, = [f for f in client.api('/Library/VirtualFolders') if f['Name'] == 'after']
    assert folder['Locations'] == [str(root)]


def second_add(client, first, original, detached, records):
    baseline = refresh(client)
    second = first.with_name('Local Signals S01E02.mp4')
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'color=blue:size=64x48:rate=1',
                    '-t', '600', '-threads', '1', '-c:v', 'mpeg4', second], check=True, timeout=10)
    time.sleep(4)
    assert second not in catalog(client) and baseline[0] == 'Idle'
    assert all(records(item) == saved for item, saved in detached.items())
    client.api('/Library/Media/Updated', dict(Updates=[dict(Path=str(second), UpdateType='Created')]))
    for _ in range(16):
        time.sleep(0.5)
        assert refresh(client) == baseline
    items = catalog(client)
    assert items[first]['Id'] == original['Id']
    assert items[second]['SeriesId'] == original['SeriesId']
    assert items[second]['SeriesName'] == 'Local Signals'
    play(client, items[second]['Id'], second)
    for item, saved in detached.items():
        print('post-scan', item, len(records(item)), records(item) == saved, baseline, flush=True)
        assert records(item) == saved
    assert refresh(client) == baseline


def verify(client, process, a, b):
    users = client.setup(process)
    case, action = Path('case').read_text().split(':')
    config = client.api('/System/Configuration')
    client.api('/System/Configuration', dict(config, LibraryMonitorDelay=2))
    other = b.parents[2] / 'Separate Signals/Season 01/Separate Signals S01E01.mp4'
    other.parent.mkdir(parents=True)
    shutil.copyfile(a, other)
    (other.parents[1] / 'tvshow.nfo').write_text(
        '<tvshow><title>Separate Signals</title><uniqueid type="tvdb">9999922</uniqueid></tvshow>')
    movies = Path('/probe/movies')
    film = movies / 'Old Signal (2019)/Old Signal (2019).mp4'
    film.parent.mkdir(parents=True)
    shutil.copyfile(a, film)
    for name in ('before', 'after', 'movies'):
        kind = 'movies' if name == 'movies' else 'tvshows'
        client.api(f'/Library/VirtualFolders?name={name}&collectionType={kind}&paths=/probe/{name}&refreshLibrary=false',
                   dict(LibraryOptions=dict(EnableRealtimeMonitor=False)))
    client.scan(3)
    baseline = refresh(client)
    rows = catalog(client)
    paths = (a, b, other, film)
    print(case, action, baseline, [(rows[p]['SeriesName'], rows[p]['SeriesId']) for p in paths[:3]], flush=True)
    assert rows[a]['SeriesName'] == rows[b]['SeriesName'] != rows[other]['SeriesName']
    assert len({rows[p]['SeriesId'] for p in paths[:3]}) == 3
    records = runpy.run_path('probe.py')['records']
    saved = {}
    for path in paths:
        item = rows[path]['Id']
        for i, user in enumerate(users, 1):
            client.history(item, user, dict(ItemId=item, PlayCount=i, PlaybackPositionTicks=i*900000000,
                                            IsFavorite=True, Played=False, LastPlayedDate='2026-01-01T01:00:00Z'))
        saved[path] = records(item)
        assert len(saved[path]) == (2 if path == film else 4)
        path.rename('/probe/' + item + '.mp4')
    if case == 'moved':
        switch_root(client)
    target = {
        'moved': b.parents[2] / 'simon/Local Signals/Season 01/Local Signals S01E01.mp4',
        'same': a.with_name('Local Signals S01E02.mp4'),
        'season': a.parents[1] / 'Season 02/Local Signals S02E01.mp4',
        'show': a.parents[2] / 'Other Signals/Season 01/Other Signals S01E01.mp4',
        'movie': movies / 'Signal (2020)/Signal (2020).mp4',
    }[case]
    target.parent.mkdir(parents=True, exist_ok=True)
    if case == 'moved':
        for file in (b.parents[1] / 'tvshow.nfo', b.with_suffix('.nfo')):
            shutil.copyfile(file, b.parents[2] / 'simon' / file.relative_to(b.parents[2]))
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'color=red:size=64x48:rate=1',
                    '-t', '600', '-threads', '1', '-c:v', 'mpeg4', target], check=True, timeout=10)
    time.sleep(4)
    assert {p: row['Id'] for p, row in catalog(client).items()} == {p: rows[p]['Id'] for p in paths}
    assert refresh(client) == baseline
    for path in paths:
        assert not path.exists() and records(rows[path]['Id']) == saved[path]
    if action == 'created':
        client.api('/Library/Media/Updated', dict(Updates=[dict(Path=str(target), UpdateType='Created')]))
    elif action == 'full':
        client.api('/Library/Refresh', {})
    else:
        assert action == 'none'
    states = set()
    for _ in range(16):
        time.sleep(0.5)
        states.add(refresh(client))
    items = catalog(client)
    if target in items:
        play(client, items[target]['Id'], target)
    states.add(refresh(client))
    print('refresh', states, flush=True)
    for path in paths:
        current = records(rows[path]['Id'])
        print(path, path in items, len(current), '/', len(saved[path]), current == saved[path], flush=True)
    assert (target in items) == (action != 'none')
    detached = set()
    if case == 'moved' and action != 'none':
        assert items[target]['SeriesName'] == ('simon' if action == 'created' else 'Local Signals')
    if action == 'full':
        state, end = refresh(client)
        assert state == 'Idle' and end > baseline[1] and (state, end) in states
        if case == 'moved':
            detached = {b, other}
        lost = set(paths) - detached
    else:
        assert states == {baseline}
        lost = set()
        if action == 'created':
            lost = {'moved': {b, other}, 'movie': {film}}.get(case, {a})
    for path in paths:
        item = rows[path]['Id']
        assert records(item) == ([] if path in lost else saved[path]), path
        if path in lost or path in detached:
            assert path not in items, path
        else:
            assert items[path]['Id'] == item, path
    if detached:
        second_add(client, target, items[target], {rows[p]['Id']: saved[p] for p in detached}, records)


if __name__ == '__main__':
    sandbox = runpy.run_path(str(Path(__file__).with_name('media-custody-history.py')))['sandbox']
    cases = ['same:none', 'same:created', 'season:created', 'show:created', 'movie:created', 'same:full']
    cases.extend(['moved:none', 'moved:created', 'moved:full'])
    for label in sys.argv[1:] or cases:
        with tempfile.NamedTemporaryFile(dir='/var/tmp') as case:
            Path(case.name).write_text(label)
            sandbox(__file__, [(case.name, 'case')])
