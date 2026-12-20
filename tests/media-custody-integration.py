"""Run on aka with python3 SCRIPT PLUGIN modules/media-custody.py scripts/media-scryer-common.py.

Append copy-unlink or replace for a separate safety probe. Both must fail
until the controller protects the authorized file across the grant boundary.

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
        if hasattr(self.server, "api"):
            from media_custody_native import handle
            return handle(self.connection, self.server)
        self.connection.settimeout(3)
        actor, item, operation = self.rfile.readline(128).decode().split()
        token = str(uuid.uuid4())
        preview = dict(actor=actor, item=item, eventId=operation, token=token,
                       path=str(self.server.path), files=1)
        self.server.events.append(('preview', uuid.UUID(actor), uuid.UUID(item), uuid.UUID(operation)))
        self.wfile.write((json.dumps(preview) + '\n').encode())
        if self.rfile.readline(64).decode().strip() != token:
            return
        self.server.events.append(('confirm', self.server.path.exists()))
        self.wfile.write(self.server.reply)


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
    assert server.events == ['suspended', mode]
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
    api = client.api
    server.path = file
    assert item['Path'] == str(file) and file.is_file()
    identity = uuid.UUID(item['Id'])
    single = '/Items/' + item['Id']
    batch = '/Items?ids=' + item['Id']
    server.reply = b'ok\n'
    status = api(batch + ',' + str(uuid.uuid4()), delete=True)
    assert status == 403 and file.exists() and not server.events, (status, server.events)
    print('DeleteItems: 403 multi-item refusal, no custody request, file retained')
    server.reply = b'error\n'
    status = api(single, delete=True)
    assert status == 503 and file.exists(), status
    preview, confirmation = server.events
    assert preview[:3] == ('preview', client.actor, identity) and confirmation == ('confirm', True)
    print('DeleteItem: 503 on socket error response, file retained')
    from media_custody_native import running, NEXT, readback
    with running(NEXT) as native:
        assert readback(native) is True
        server.api = native
        server.events.clear()
        if mode != "normal":
            return check_race(mode, client, server, item, native)
        policy = api("/Users/Me")["Policy"]
        endpoint = f"/Users/{client.actor}/Policy"
        denied = dict(policy, EnableContentDeletion=False, EnableContentDeletionFromFolders=[])
        server.before_controller = lambda: api(endpoint, denied)
        status = api(single, delete=True)
        assert status == 401 and file.exists(), (status, server.events)
        assert readback(native) is True and server.events == ["suspended"]
        assert not json.loads(Path("deletion-holds.json").read_text())
        print("DeleteItem 401 after suspension: file retained, monitoring restored, hold released")
        api(endpoint, policy)
        server.before_controller = None
        server.events.clear()
        status = api(single, delete=True)
        assert status == 204 and not file.exists(), (status, server.events)
        assert server.events == ["suspended"] and readback(native) is False
        [hold] = json.loads(Path("deletion-holds.json").read_text())
        assert hold["episodeId"] == "episode" and hold["titleId"] == "fixture"
        entries = json.loads(Path("deletion-events.json").read_text())
        assert entries[hold["eventId"]] == ["done", hold]
        assert sorted(state for state, _ in entries.values()) == ["done", "failure"]
        print("DeleteItem 204: file removed, monitoring off, hold retained")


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
    elif len(sys.argv) == 5 and sys.argv[4] in ('copy-unlink', 'replace'):
        sandbox(Path(sys.argv[1]), sys.argv[4])
    else:
        raise SystemExit(__doc__)
