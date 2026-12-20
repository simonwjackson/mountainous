"""Run with python3 SCRIPT /nix/store/...-media-custody-plugin on a disposable test host.

PATH: bubblewrap, jellyfin, ffmpeg. Requires unprivileged user namespaces.
The outer process exposes only the store and fresh scratch to the server.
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


def sandbox(plugin):
    with tempfile.TemporaryDirectory(dir='/var/tmp') as tmp:
        root = Path(tmp)
        if shutil.disk_usage(root).free < 3 * 1024**3:
            raise RuntimeError('need 3 GiB free')
        shutil.copy(__file__, root / 'probe.py')
        (root / "passwd").write_text(f"fixture:x:{os.getuid()}:{os.getgid()}:Test:/probe:/bin/sh\n")
        destination = root / 'data/plugins/MediaCustody'
        destination.mkdir(parents=True)
        shutil.copy(plugin / 'MediaCustody.dll', destination)
        subprocess.run([
            'bwrap', '--unshare-all', '--die-with-parent', '--new-session', '--clearenv',
            '--ro-bind', '/nix/store', '/nix/store', '--proc', '/proc', '--dev', '/dev',
            '--ro-bind', str(root / 'passwd'), '/etc/passwd', '--tmpfs', '/run', '--bind', tmp, '/probe', '--chdir', '/probe',
            '--setenv', 'USER', 'fixture', '--setenv', 'HOME', '/probe', '--setenv', 'TMPDIR', '/probe',
            '--setenv', 'DOTNET_PROCESSOR_COUNT', '2', '--setenv', 'PATH',
            ':'.join(str(Path(shutil.which(tool)).parent) for tool in ('ffmpeg', 'jellyfin')),
            sys.executable, '/probe/probe.py', '--inside',
        ], timeout=110, check=True)


class Custody(socketserver.StreamRequestHandler):
    def handle(self):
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
        if self.server.reply == b'ready\n':
            self.server.events.append((self.rfile.readline(64).decode().strip(), self.server.path.exists()))
            self.wfile.write(b'ok\n')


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


def verify(client, server, item, file):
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
    server.reply = b'ready\n'
    status = api(batch, delete=True)
    assert status == 204 and not file.exists(), status
    new, confirmation, result = server.events[2:]
    assert new[:3] == preview[:3] and new[3] != preview[3]
    assert confirmation == ('confirm', True) and result == ('success', False)
    print('DeleteItems: 204 single episode, matching preview, confirmation and success, file removed')


def exercise():
    episode = Path('/probe/tv/Local Signals/Season 01/Local Signals S01E01.mp4')
    episode.parent.mkdir(parents=True)
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=160x90:rate=12',
                    '-t', '3', '-threads', '1', '-c:v', 'mpeg4', episode], check=True, timeout=10)
    with socketserver.UnixStreamServer('/run/media-custody.sock', Custody) as server:
        server.events = []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        process = subprocess.Popen(['jellyfin', '--datadir', '/probe/data', '--configdir', '/probe/config',
                                    '--cachedir', '/probe/cache', '--nowebclient'],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
        try:
            client = Jellyfin()
            verify(client, server, client.setup(process), episode)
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
    if sys.argv[1] == '--inside' and Path(__file__) == Path('/probe/probe.py'):
        exercise()
    else:
        sandbox(Path(sys.argv[1]))
