#!/usr/bin/env -S nix shell nixpkgs#python3 nixpkgs#bubblewrap nixpkgs#ffmpeg nixpkgs#jellyfin --command python3
"""Scheduled scan only inside the disposable history sandbox."""
import json
from pathlib import Path
import runpy
import sqlite3
import subprocess
import sys
import time
import uuid
from contextlib import closing


def capture(name):
    with closing(sqlite3.connect('file:/probe/data/data/jellyfin.db?mode=ro', uri=True)) as source:
        with closing(sqlite3.connect(name)) as target:
            source.backup(target)


def verify(client, process, a, b):
    records = runpy.run_path('media-custody-history.py')['records']
    users = client.setup(process)
    for name in ('before', 'after'):
        client.api(f'/Library/VirtualFolders?name={name}&collectionType=tvshows&paths=/probe/{name}&refreshLibrary=false',
                   dict(LibraryOptions=dict(EnableRealtimeMonitor=False)))
    rows = client.scan(2)
    old, new = rows[str(a)], rows[str(b)]
    for user in users:
        for item, ticks in [(old, 900000000), (new, 1200000000)]:
            client.history(item, user, dict(ItemId=item, PlayCount=3, PlaybackPositionTicks=ticks, Played=False))
    stale, live = records(old), records(new)
    assert len(stale) == len(live) == 4
    a.rename('/probe/retired.mp4')
    a.with_suffix('.nfo').rename('/probe/retired.nfo')
    capture('before.db')
    private = Path('baseline')
    private.mkdir(mode=0o700)
    Path('status').mkdir(mode=0o700)
    scope = private / 'scope.json'
    scope.write_text(json.dumps([dict(item=str(uuid.UUID(old)).upper(), path=str(a), history=4)]))
    scope.chmod(0o600)
    watch = [sys.executable, 'media-history-watch.py', private]
    subprocess.run([*watch, '--initialize', 'before.db'], check=True, timeout=6)
    original = (private / 'baseline.json').read_bytes()

    def check(code, missing):
        result = subprocess.run([*watch, '--check', '/readonly/data/jellyfin.db', 'status'], timeout=6)
        assert result.returncode == code
        status = json.loads(Path('status/status.json').read_text())
        assert status['protectedKeys'] == 4 and status['missingKeys'] == missing
        assert (private / 'baseline.json').read_bytes() == original

    check(0, 0)
    task, = [t for t in client.api('/ScheduledTasks') if t['Key'] == 'RefreshLibrary']
    client.api('/ScheduledTasks/Running/' + task['Id'], {})
    for _ in range(100):
        time.sleep(0.25)
        if not records(old) and client.api('/ScheduledTasks/' + task['Id'])['State'] == 'Idle':
            break
    else:
        raise RuntimeError('scheduled loss not reproduced')
    assert records(new) == live
    print('RefreshLibrary removed 4/4 stale rows; 4/4 conflicting destination rows unchanged.', flush=True)
    check(1, 4)
    print('Live read-only watchdog detected all four missing keys; baseline unchanged.', flush=True)
    capture('after.db')
    Path('state').mkdir(mode=0o700)
    for name, options, code in [('before.db', ['--initialize'], 0), ('after.db', [], 1)]:
        result = subprocess.run([sys.executable, 'media-custody-guard.py', name, 'state', *options],
                                capture_output=True, text=True, timeout=6)
        assert result.returncode == code, result.stderr
    assert json.loads(result.stdout)['incidents'] == [dict(before=1, after=2, missingRows=4, identityDrift=0)]
    first, second = json.loads(Path('state/history.json').read_text())['versions']
    source, destination = [str(uuid.UUID(item)).upper() for item in (old, new)]
    assert first['snapshot']['items'][source]['rows'] == stale
    assert second['delta']['missing'] == {source: [[r['UserId'], r['CustomDataKey']] for r in stale]}
    for version in (first, second):
        assert version['snapshot']['items'][destination]['rows'] == live
    assert not records(old) and records(new) == live
    print('Guard detected all four missing keys; archived both resume states without restoration.')


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    history = tests / 'media-custody-history.py'
    modules = tests.parent / 'modules'
    runpy.run_path(str(history))['sandbox'](__file__, [history, modules / 'media-custody-reconcile.py',
                                                      modules / 'media-custody-guard.py',
                                                      modules / 'media-history-watch.py'], readonly_data=True)
