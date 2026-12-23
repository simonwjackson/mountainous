"""Run on aka with python3 SCRIPT PLUGIN modules/media/custody/media-custody.py scripts/media-scryer-common.py.

Append quarantine to verify a non-destructive snapshot and catalog hold.
Keep media_custody_quarantine.py and media-custody-visibility.py alongside it.

Append copy-unlink or replace to arm a safety probe. A refused action must
leave the probe untriggered, the file intact and monitoring unchanged.

Keep media_custody_native.py beside this script. PATH needs bubblewrap,
ffmpeg, pinned Jellyfin and official Scryer. Requires user namespaces.
"""
import http.client
import json
import os
from pathlib import Path
import secrets
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def sandbox(plugin, mode):
    with tempfile.TemporaryDirectory(dir='/var/tmp') as tmp:
        root = Path(tmp)
        if shutil.disk_usage(root).free < 3 * 1024**3:
            raise RuntimeError('need 3 GiB free')
        shutil.copy(__file__, root / 'probe.py')
        shutil.copy(Path(sys.argv[2]).with_name("media-custody-activation.py"), root / "activation.py")
        for source, name in zip(sys.argv[2:], ('custody.py', 'common.py')):
            shutil.copy(source, root / name)
        shutil.copy(Path(__file__).with_name('media_custody_native.py'), root)
        if mode == "quarantine":
            for name in ("media_custody_quarantine.py", "media-custody-visibility.py"):
                shutil.copy(Path(__file__).with_name(name), root)
        (root / "passwd").write_text(f"fixture:x:{os.getuid()}:{os.getgid()}:Test:/probe:/bin/sh\n")
        destination = root / 'data/plugins/MediaCustody'
        destination.mkdir(parents=True)
        shutil.copy(plugin / 'MediaCustody.dll', destination)
        subprocess.run([
            'bwrap', '--unshare-all', '--die-with-parent', '--new-session', '--clearenv',
            '--ro-bind', '/nix/store', '/nix/store', '--proc', '/proc', '--dev', '/dev',
            '--ro-bind', '/etc/ssl/certs/ca-certificates.crt', '/etc/ssl/certs/ca-certificates.crt',
            '--ro-bind', str(root / 'passwd'), '/etc/passwd', '--tmpfs', '/run', '--bind', tmp, '/probe', '--chdir', '/probe',
            '--setenv', 'USER', 'fixture', '--setenv', 'HOME', '/probe', '--setenv', 'TMPDIR', '/probe',
            '--setenv', 'DOTNET_PROCESSOR_COUNT', '2', '--setenv', 'PATH',
            ':'.join(str(Path(shutil.which(tool)).parent) for tool in ('ffmpeg', 'jellyfin', 'scryer')),
            sys.executable, '/probe/probe.py', '--inside', mode,
        ], timeout=110, check=True)


class Custody(socketserver.StreamRequestHandler):
    def handle(self):
        from activation import require_peer
        require_peer(self.connection, os.getuid(), self.server.jellyfin_pid)
        from media_custody_native import handle
        self.server.events.append("connected")
        handle(self.connection, self.server)


class Jellyfin:
    authorization = 'MediaBrowser Client="Custody", Device="Test", DeviceId="probe", Version="1"'

    def api(self, path, body=None, *, delete=False):
        client = http.client.HTTPConnection('127.0.0.1', 8096, timeout=12)
        try:
            method = 'DELETE' if delete else 'POST' if body is not None else 'GET'
            client.request(method, path, None if body is None else json.dumps(body),
                           {'Content-Type': 'application/json', 'Authorization': self.authorization})
            response = client.getresponse()
            data = response.read()
            if delete:
                return response.status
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
        self.actor = uuid.UUID(session['User']['Id'])
        self.authorization += ', Token="' + session['AccessToken'] + '"'
        [plugin] = [p for p in self.api('/Plugins') if p['Name'] == 'Media Custody']
        assert plugin['Status'] == 'Active', plugin['Status']
        print('Media Custody active', flush=True)
        self.api('/Library/VirtualFolders?name=Fixture&collectionType=tvshows&paths=/probe/tv&refreshLibrary=true', {})
        for _ in range(60):
            items = self.api('/Items?Recursive=true&IncludeItemTypes=Episode&Fields=Path')['Items']
            if items:
                [episode] = items
                return episode
            time.sleep(0.5)
        raise RuntimeError('no episode scanned')



def check_race(mode, client, server, item, native):
    """Safety check: a move must not commit, and a different inode must survive."""
    from media_custody_native import readback
    path = server.path
    assert path.resolve(strict=True).is_relative_to('/probe/tv')
    original = path.read_bytes()
    before = path.stat()
    saved = Path('/probe/moved.mp4')
    replacement = b'unrelated synthetic file'

    def change_after_grant():
        if mode == 'copy-unlink':
            shutil.copyfile(path, saved)
            assert saved.stat().st_ino != before.st_ino and saved.read_bytes() == original
            path.unlink()
        else:
            path.rename(saved)
            path.write_bytes(replacement)
            assert saved.stat().st_ino == before.st_ino and path.stat().st_ino != before.st_ino
        server.events.append(mode)

    server.before_controller = change_after_grant
    status = client.api('/Items/' + item['Id'], delete=True)
    if status == 403 and not server.events:
        assert path.stat().st_ino == before.st_ino and path.read_bytes() == original
        assert not saved.exists() and readback(native) is True
        assert not Path("deletion-holds.json").exists() and not Path("deletion-events.json").exists()
        print(f"DeleteItem {mode}: 403 before grant, no custody request, original intact")
        return
    assert server.events == ["connected", "suspended", mode], (status, server.events)
    assert saved.read_bytes() == original
    [hold] = json.loads(Path('deletion-holds.json').read_text())
    event = hold['eventId']
    state, scope = json.loads(Path('deletion-events.json').read_text())[event]
    phase = json.loads(Path(f'session-{event}.json').read_text())['phase']
    monitored = readback(native)
    intact = path.exists() and path.read_bytes() == replacement
    print(json.dumps(dict(mode=mode, status=status, moved_bytes=len(original), original_survives=True,
                          replacement_intact=intact if mode == 'replace' else None, state=state,
                          phase=phase, monitored=monitored, held=hold == scope)), flush=True)
    assert not monitored and scope == hold
    if mode == 'replace':
        assert intact, 'controller removed a different inode after grant'
    assert state == 'intent' and phase == 'awaiting-result', 'move incorrectly committed as deletion'


def verify(client, server, item, file, mode):
    from media_custody_native import running, NEXT, readback
    server.path = file
    assert item['Path'] == str(file) and file.is_file()
    with running(NEXT) as native:
        assert readback(native) is True
        server.api = native
        server.before_controller = None
        if mode == "quarantine":
            from media_custody_quarantine import verify_hold
            verify_hold(client, native, file, item["Id"])
            assert not server.events
            return
        if mode != 'normal':
            return check_race(mode, client, server, item, native)
        original = file.read_bytes()
        batch = '/Items?ids=' + item['Id']
        for route in ('/Items/' + item['Id'], batch, batch + ',' + str(uuid.uuid4())):
            status = client.api(route, delete=True)
            assert status == 403 and not server.events, (status, server.events)
            assert file.read_bytes() == original and readback(native) is True
            assert not Path('deletion-events.json').exists()
        print('DeleteItem and single/multi DeleteItems: 403, no custody request, file and monitoring intact')

def exercise(mode):
    episode = Path('/probe/tv/Local Signals/Season 01/Local Signals S01E01.mp4')
    episode.parent.mkdir(parents=True)
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=160x90:rate=12',
                    '-t', '3', '-threads', '1', '-c:v', 'mpeg4', episode], check=True, timeout=10)
    from media_custody_native import seed
    seed(episode)
    episode.with_suffix(".nfo").write_text("<episodedetails><title>Signals</title><season>1</season><episode>1</episode><uniqueid type=\"tvdb\">987654321</uniqueid></episodedetails>")
    with socketserver.UnixStreamServer("/run/media-custody.sock", Custody) as server:
        server.events = []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        process = subprocess.Popen(['jellyfin', '--datadir', '/probe/data', '--configdir', '/probe/config',
                                    '--cachedir', '/probe/cache', '--nowebclient'],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
        try:
            server.jellyfin_pid = process.pid
            client = Jellyfin()
            verify(client, server, client.setup(process), episode, mode)
        finally:
            process.terminate()
            try:
                process.wait(8)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            server.shutdown()


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('assertions required')
    if len(sys.argv) == 3 and sys.argv[1] == '--inside' and Path(__file__) == Path('/probe/probe.py'):
        exercise(sys.argv[2])
    elif len(sys.argv) == 4:
        sandbox(Path(sys.argv[1]), 'normal')
    elif len(sys.argv) == 5 and sys.argv[4] in ('copy-unlink', 'replace', 'quarantine'):
        sandbox(Path(sys.argv[1]), sys.argv[4])
    else:
        raise SystemExit(__doc__)
