"""Run with python3 SCRIPT on a disposable test host.

PATH: bubblewrap, jellyfin, ffmpeg. Requires unprivileged user namespaces.
The outer process exposes only the store and fresh scratch to the server.
"""
import http.client
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid


def sandbox(scenario=None, support=(), shows=None, readonly_data=False, timeout=110):
    with tempfile.TemporaryDirectory(dir='/var/tmp') as tmp:
        root = Path(tmp)
        if shutil.disk_usage(root).free < 3 * 1024**3:
            raise RuntimeError('need 3 GiB free')
        shutil.copy(__file__, root / 'probe.py')
        if scenario:
            shutil.copy(scenario, root / 'scenario.py')
        for source in support:
            if isinstance(source, tuple):
                file, name = source
                shutil.copy(file, root / name)
            else:
                shutil.copy(source, root)
        extra = []
        if readonly_data:
            (root / "data").mkdir()
            extra = ["--ro-bind", str(root / "data"), "/readonly"]
        if shows:
            plugin = root / 'package'
            plugin.mkdir(parents=True)
            shutil.copy(shows, plugin / 'CustodyShows.dll')
            (root / 'tv').mkdir()
            (root / 'persistent').mkdir(mode=0o700)
            (root / 'plugin-runtime').mkdir(mode=0o700)
            extra = ['--bind', str(root / 'tv'), '/srv/range/media/tv',
                     '--bind', str(root / 'plugin-runtime'), '/probe/data/plugins/CustodyShows',
                     '--ro-bind', str(plugin / 'CustodyShows.dll'), '/probe/data/plugins/CustodyShows/CustodyShows.dll',
                     '--ro-bind', str(root / 'persistent'), '/run/custody-shows']
        (root / "passwd").write_text(f"fixture:x:{os.getuid()}:{os.getgid()}:Test:/probe:/bin/sh\n")
        subprocess.run([
            'bwrap', '--unshare-all', '--die-with-parent', '--new-session', '--clearenv',
            '--ro-bind', '/nix/store', '/nix/store', '--proc', '/proc', '--dev', '/dev',
            '--ro-bind', str(root / 'passwd'), '/etc/passwd', '--tmpfs', '/run', '--bind', tmp, '/probe', '--chdir', '/probe',
            '--setenv', 'USER', 'fixture', '--setenv', 'HOME', '/probe', '--setenv', 'TMPDIR', '/probe',
            '--setenv', 'DOTNET_PROCESSOR_COUNT', '2', '--setenv', 'PATH',
            ':'.join(str(Path(shutil.which(tool)).parent) for tool in ('ffmpeg', 'jellyfin')),
            *extra, sys.executable, '/probe/probe.py', '--inside',
        ], timeout=timeout, check=True)


class Jellyfin:
    authorization = 'MediaBrowser Client="Custody", Device="Test", DeviceId="probe", Version="1"'

    def api(self, path, body=None):
        if body is not None and path.startswith('/Items/'):
            raise RuntimeError('metadata edits forbidden')
        client = http.client.HTTPConnection('127.0.0.1', 8096, timeout=12)
        try:
            method = 'POST' if body is not None else 'GET'
            client.request(method, path, None if body is None else json.dumps(body),
                           {'Content-Type': 'application/json', 'Authorization': self.authorization})
            response = client.getresponse()
            data = response.read()
            if not 200 <= response.status < 300:
                raise RuntimeError(f'{method} {path}: {response.status}')
            return json.loads(data) if data else None
        finally:
            client.close()

    def setup(self, process):
        for _ in range(80):
            if process.poll() is not None:
                raise RuntimeError('Jellyfin exited during startup')
            try:
                if self.api('/System/Info/Public').get('StartupWizardCompleted') is False:
                    break
            except (ConnectionError, ValueError, RuntimeError):
                pass
            time.sleep(0.5)
        else:
            raise RuntimeError('fresh Jellyfin did not start')
        password = secrets.token_urlsafe(32)
        self.api('/Startup/Configuration', dict(UICulture='en-US', MetadataCountryCode='US', PreferredMetadataLanguage='en'))
        self.api('/Startup/User')
        self.api('/Startup/User', dict(Name='fixture', Password=password))
        self.api('/Startup/Complete', {})
        session = self.api('/Users/AuthenticateByName', dict(Username='fixture', Pw=password))
        self.authorization += ', Token="' + session['AccessToken'] + '"'
        assert self.api('/System/Info/Public')['Version'] == '10.11.6'
        other = self.api('/Users/New', dict(Name='viewer', Password=secrets.token_urlsafe(32)))
        return session['User']['Id'], other['Id']

    def scan(self, count, *, deadline=None):
        self.api('/Library/Refresh', {})
        started = time.monotonic()
        attempts = 0
        rows, states = [], []
        while (attempts < 75 if deadline is None else time.monotonic() < deadline):
            attempts += 1
            time.sleep(0.4)
            rows = self.api('/Items?Recursive=true&IncludeItemTypes=Episode&Fields=Path,ProviderIds')['Items']
            if len(rows) == count or (deadline is not None and attempts % 25 == 0):
                states = [task['State'] for task in self.api('/ScheduledTasks') if task['Key'] == 'RefreshLibrary']
                if deadline is not None and (attempts % 25 == 0 or states == ['Idle']):
                    print(f'Scan {time.monotonic()-started:.1f}s: {len(rows)}/{count}, {states}', flush=True)
                if len(rows) == count and states == ['Idle']:
                    return {row['Path']: row['Id'] for row in rows}
        raise RuntimeError(f'expected {count} episodes; got {len(rows)}, RefreshLibrary {states}')

    def history(self, item, user, body=None):
        return self.api(f'/UserItems/{item}/UserData?userId={user}', body)


def records(item):
    with sqlite3.connect('file:/probe/data/data/jellyfin.db?mode=ro', uri=True) as db:
        db.row_factory = sqlite3.Row
        return [dict(row) for row in db.execute('SELECT * FROM UserData WHERE ItemId=? ORDER BY UserId,CustomDataKey',
                                                (str(uuid.UUID(item)).upper(),))]


def verify(client, process, a, b):
    control, copy_user = client.setup(process)
    new_only, overlap = [client.api('/Users/New', dict(Name=name, Password=secrets.token_urlsafe(32)))['Id']
                         for name in ('destination', 'overlap')]
    for name in ('before', 'after'):
        client.api(f'/Library/VirtualFolders?name={name}&collectionType=tvshows&paths=/probe/{name}&refreshLibrary=false', {})
    rows = client.scan(2)
    old, new = rows[str(a)], rows[str(b)]
    assert old != new and not records(old) and not records(new)
    payload = dict(Played=False, PlayCount=3, PlaybackPositionTicks=900000000, IsFavorite=True,
                   LastPlayedDate='2026-01-01T01:00:00Z', Key='legacy', ItemId=old)
    for user in (control, copy_user, overlap):
        client.history(old, user, payload)
    client.history(new, new_only, dict(payload, ItemId=new, Played=True, PlaybackPositionTicks=0))
    client.history(new, overlap, dict(payload, ItemId=new, PlayCount=4, PlaybackPositionTicks=1200000000))

    def user_rows(item, user):
        return [r for r in records(item) if uuid.UUID(r['UserId']) == uuid.UUID(user)]

    # Only the fixture's disjoint viewer is copied. The API returns one DTO
    # per user/item, not one per key. Refuse divergent source rows.
    source = user_rows(old, copy_user)
    assert len(source) == 2 and not user_rows(new, copy_user)
    assert source[0] == dict(source[1], CustomDataKey=source[0]['CustomDataKey'])
    assert {r['CustomDataKey'] for r in source} == {str(uuid.UUID(old)), '9999921001001'}
    assert client.history(new, copy_user)['PlayCount'] == 0
    visible = client.history(old, copy_user)
    assert visible['PlaybackPositionTicks'] == 900000000 and visible['PlayCount'] == 3
    assert visible['IsFavorite'] and not visible['Played'] and visible['LastPlayedDate'].startswith('2026-01-01')
    existing = records(new)
    client.history(new, copy_user, dict(visible, ItemId=new))
    copied = user_rows(new, copy_user)
    assert {r['CustomDataKey'] for r in copied} == {str(uuid.UUID(new)), '9999921001001'}
    for row in copied:
        assert row == dict(source[0], ItemId=str(uuid.UUID(new)).upper(), CustomDataKey=row['CustomDataKey'])
    assert all(row in records(new) for row in existing)
    assert client.history(old, overlap)['PlaybackPositionTicks'] == 900000000
    assert client.history(new, overlap)['PlaybackPositionTicks'] == 1200000000
    snapshot = records(new)
    assert len(snapshot) == len(records(old)) == 6
    print('Two server-generated keys per viewer; supplied legacy key ignored. Disjoint copy verified.')

    # Simulate a stale path without deleting media. Only this private Jellyfin
    # instance is scanned. Capture both API and database postconditions.
    retired = a.rename('/probe/retired.mp4')
    assert client.scan(1) == {str(b): new}
    assert retired.is_file() and b.is_file()
    assert not records(old) and records(new) == snapshot
    assert client.history(new, control)['PlaybackPositionTicks'] == 0 and not user_rows(new, control)
    assert client.history(new, new_only)['Played']
    assert client.history(new, overlap)['PlaybackPositionTicks'] == 1200000000
    result = client.history(new, copy_user)
    assert result == dict(visible, ItemId=new, Key=result['Key'])
    print('Rescan: 0/6 old rows, 6/6 destination rows unchanged. Uncopied viewer lost resume; '
          'copied viewer 90s; overlap retained destination 120s; destination-only played survived.')


def exercise(check=verify):
    a, b = [Path('/probe') / root / 'Local Signals/Season 01/Local Signals S01E01.mp4'
            for root in ('before', 'after')]
    for file in (a,b):
        file.parent.mkdir(parents=True)
        (file.parent.parent / "tvshow.nfo").write_text("<tvshow><title>Local Signals</title><uniqueid type=\"tvdb\">9999921</uniqueid></tvshow>")
        file.with_suffix(".nfo").write_text("<episodedetails><title>First</title><uniqueid type=\"tvdb\">9999931</uniqueid></episodedetails>")
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=64x48:rate=1',
                    '-t', '600', '-threads', '1', '-c:v', 'mpeg4', a], check=True, timeout=10)
    shutil.copyfile(a, b)
    process = subprocess.Popen(['jellyfin', '--datadir', '/probe/data', '--configdir', '/probe/config',
                                '--cachedir', '/probe/cache', '--nowebclient'],
                               stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    try:
        check(Jellyfin(), process, a, b)
    finally:
        process.terminate()
        try:
            process.wait(8)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('assertions required')
    if sys.argv[1:] == ['--inside'] and Path(__file__) == Path('/probe/probe.py'):
        if Path('scenario.py').is_file():
            import runpy
            exercise(runpy.run_path('scenario.py')['verify'])
        else:
            exercise()
    else:
        sandbox()
