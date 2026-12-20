"""A disposable acquisition. No access to deployed credentials, clients or libraries."""
from contextlib import ExitStack, contextmanager
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import socket
import shutil
import subprocess
import tempfile
import threading
import time
from urllib.parse import urlencode

from fixture import Source, generate

HOST = '127.0.0.1'


def require_space(filesystem, free):
    if filesystem not in {"bcachefs", "ext4", "btrfs", "zfs", "xfs"} or free < 102 * 1024**3:
        raise RuntimeError("fixture needs disk with 100 GiB reserve and 2 GiB for Jellyfin")


def verify_storage(path):
    filesystem = subprocess.check_output(["findmnt", "-n", "-o", "FSTYPE", "-T", path], text=True, timeout=3).strip()
    require_space(filesystem, shutil.disk_usage(path).free)


def verify_vpn():
    vpn = Path('/run/netns/vpn')
    if not vpn.exists() or not vpn.samefile('/proc/self/ns/net'):
        raise RuntimeError('not in vpn')
    routes = json.loads(subprocess.check_output(['ip', '-j', 'route', 'show', 'default'], timeout=3))
    if not routes or any(r['dev'] != 'wg-vpn' for r in routes):
        raise RuntimeError('no vpn route')


def playback_proof(expected, received):
    if not expected or received != expected:
        raise ValueError('playback mismatch')
    return dict(size=len(received), sha256=hashlib.sha256(received).hexdigest())


def request(port, path, data=None, headers=None, raw=False):
    client = http.client.HTTPConnection(HOST, port, timeout=15)
    try:
        client.request('GET' if data is None else 'POST', path,
                       None if data is None else json.dumps(data),
                       {'Content-Type': 'application/json', **(headers or {})})
        response = client.getresponse()
        if not 200 <= response.status < 300:
            raise ValueError('local service HTTP ' + str(response.status))
        body = response.read(4 * 1024 * 1024)
        return body if raw or not body else json.loads(body)
    finally:
        client.close()


def port_number():
    with socket.socket() as sock:
        sock.bind((HOST, 0))
        return sock.getsockname()[1]


@contextmanager
def service(root, command, port, **environment):
    process = subprocess.Popen(command, cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               env=dict(os.environ, HOME=str(root), **environment))
    try:
        for _ in range(120):
            if process.poll() is not None:
                raise RuntimeError(command[0] + ' exited')
            with socket.socket() as sock:
                if not sock.connect_ex((HOST, port)):
                    break
            time.sleep(0.25)
        else:
            raise RuntimeError(command[0] + ' startup timeout')
        yield
    finally:
        process.terminate()
        try:
            process.wait(10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


@contextmanager
def serving(server):
    with server:
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            yield server.server_port if hasattr(server, 'server_port') else server.server_address[1]
        finally:
            server.shutdown()
            worker.join()


class Manifest(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != self.server.path:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'application/x-nzb')
        self.send_header('Content-Length', str(len(self.server.payload)))
        self.end_headers()
        self.wfile.write(self.server.payload)


def await_ready(probe, name):
    # The bootstrap listener can close before the application starts serving.
    # Retry only a read, never the subsequent configuration or submission.
    deadline = time.monotonic() + 30
    for _ in range(60):
        try:
            if probe():
                return
        except (ConnectionError, TimeoutError, ValueError, KeyError, http.client.HTTPException):
            pass
        if time.monotonic() >= deadline:
            break
        time.sleep(0.5)
    raise RuntimeError(name + ' readiness timeout')


def setup_scryer(stack, root, movies, downloader, key):
    port = port_number()
    password = root / 'password'
    password.write_text(secrets.token_urlsafe(36))
    stack.enter_context(service(root, ['scryer', '--data-dir', str(root / 'scryer')], port,
                                SCRYER_BIND=f'{HOST}:{port}', SCRYER_ADMIN_USERNAME='admin',
                                SCRYER_ADMIN_PASSWORD_FILE=str(password), SCRYER_AUTH_ENABLED='true',
                                SCRYER_DISABLE_SELF_UPGRADE='1'))
    headers = {}

    def graphql(query, variables=None):
        result = request(port, '/graphql', dict(query=query, variables=variables or {}), headers)
        if result.get('errors'):
            raise ValueError('Scryer refused ' + query.split('(')[0])
        return result['data']

    def mutate(name, input_type, values, fields):
        return graphql(f'mutation {name}($input:{input_type}! ){{{name}(input:$input){{{fields}}}}}',
                       dict(input=values))[name]

    await_ready(lambda: request(port, '/graphql', dict(query='{__typename}')), 'Scryer')
    session = mutate('login', 'LoginInput', dict(username='admin', password=password.read_text()),
                     'token passwordChangeRequired')
    headers['Authorization'] = 'Bearer ' + session['token']
    if session['passwordChangeRequired']:
        changed = mutate('completeRequiredPasswordChange', 'CompleteRequiredPasswordChangeInput',
                         dict(password=secrets.token_urlsafe(36)), 'token')
        headers['Authorization'] = 'Bearer ' + changed['token']
    mutate('updateMediaSettings', 'UpdateMediaSettingsInput', dict(scope='MOVIE', libraryPath=str(movies),
           renameEnabled=False, importMode='HARDLINK_OR_COPY'), 'libraryPath')
    clients = [dict(key='host', stringValue=HOST), dict(key='port', stringValue=str(downloader)),
               dict(key='use_ssl', boolValue=False), dict(key='api_key', secretValue=key)]
    mutate('createDownloadClientConfig', 'CreateDownloadClientConfigInput',
           dict(name='Local', clientType='sabnzbd', isEnabled=True, config=clients), 'id')
    libraries = graphql('{libraries{id facet roots{id path}}}')['libraries']
    [(library, folder)] = [(lib['id'], r['id']) for lib in libraries if lib['facet'] == 'MOVIE'
                           for r in lib['roots'] if r['path'] == str(movies)]
    return graphql, mutate, library, folder


def setup_downloader(stack, root, news_port):
    port = port_number()
    key = secrets.token_hex(32)
    config = root / 'config.json'
    config.write_text(json.dumps(dict(servers=[dict(host=HOST, port=news_port, tls=False,
                                                      enabled=True, connections=1)])))
    (root / 'settings.json').write_text(json.dumps(dict(apikey=key, update_checks=False, index_enabled=False,
                                                         spot_enabled=False, identity_lookup=False)))
    stack.enter_context(service(root, ['nzbfast', '--config', str(config), 'serve', '--bind', HOST,
                                      '--port', str(port), '--out', str(root / 'downloads')], port,
                                NZBFAST_PORT_LOCKED='1'))
    return port, key


def setup_jellyfin(stack, root, movies):
    port = port_number()
    directory = root / 'jellyfin'
    directory.mkdir()
    (directory / 'network.xml').write_text(f'''<NetworkConfiguration><InternalHttpPort>{port}</InternalHttpPort>
        <LocalNetworkAddresses><string>{HOST}</string></LocalNetworkAddresses>
        <EnableRemoteAccess>false</EnableRemoteAccess><EnableUPnP>false</EnableUPnP></NetworkConfiguration>''')
    stack.enter_context(service(root, ['jellyfin', '--datadir', str(root / 'data'), '--configdir', str(directory),
                                       '--cachedir', str(root / 'cache'), '--nowebclient'], port))
    headers = {'Authorization': 'MediaBrowser Client="Unzen", Device="Fixture", DeviceId="local", Version="1"'}
    password = secrets.token_urlsafe(36)

    def api(path, data=None, raw=False):
        return request(port, path, data, headers, raw)

    await_ready(lambda: api('/System/Info/Public')['StartupWizardCompleted'] is False, 'Jellyfin')
    api('/Startup/Configuration', dict(UICulture='en-US', MetadataCountryCode='US', PreferredMetadataLanguage='en'))
    api('/Startup/User')
    api('/Startup/User', dict(Name='fixture', Password=password))
    api('/Startup/Complete', {})
    session = api('/Users/AuthenticateByName', dict(Username='fixture', Pw=password))
    headers['Authorization'] += ', Token="' + session['AccessToken'] + '"'
    api('/Library/VirtualFolders?' + urlencode(dict(name='Fixture', collectionType='movies', paths=str(movies),
                                                  refreshLibrary='false')), {})
    return api


def exercise(root, claim):
    # DynamicUser links StateDirectory into /var/lib/private. Both services
    # and the containment check must use the same physical directory.
    root = root.resolve(strict=True)
    movies = root / 'movies'
    movies.mkdir()
    (root / 'downloads').mkdir()
    fixture = generate(root)
    expected = fixture.read_bytes()
    with ExitStack() as stack:
        source = Source(fixture)
        news_port = stack.enter_context(serving(source))
        server = ThreadingHTTPServer((HOST, 0), Manifest)
        server.path = '/' + secrets.token_hex(24) + '.nzb'
        server.payload = source.nzb.encode()
        port = stack.enter_context(serving(server))
        downloader, key = setup_downloader(stack, root, news_port)
        graphql, mutate, library, folder = setup_scryer(stack, root, movies, downloader, key)
        jellyfin = setup_jellyfin(stack, root, movies)
        verify_vpn()
        claim.touch(exist_ok=False)
        job = mutate('addTitleAndQueueDownload', 'AddTitleInput', dict(
            name='Unzen Signals', year=2026, libraryId=library, facet='MOVIE', monitored=False, tags=[],
            options=dict(rootFolderId=folder), sourceHint=f'http://{HOST}:{port}{server.path}',
            sourceKind='NZB_URL', sourceTitle=fixture.stem), 'title{id} downloadJobId reusedQueuedDownload')
        if not job['downloadJobId'] or job['reusedQueuedDownload']:
            raise RuntimeError('expected fresh download')
        for _ in range(120):
            title = graphql('query($id:ID!){title(id:$id){mediaFiles{filePath}}}', dict(id=job['title']['id']))['title']
            if source.served and title['mediaFiles']:
                break
            time.sleep(3)
        else:
            raise RuntimeError('no verified transfer and import')
        [media] = title['mediaFiles']
        imported = Path(media['filePath']).resolve(strict=True)
        if not imported.is_relative_to(movies):
            raise RuntimeError('import outside fixture library')
        if imported.read_bytes() != expected:
            raise RuntimeError('imported bytes differ')
        jellyfin('/Library/Refresh', {})
        for _ in range(60):
            items = jellyfin('/Items?Recursive=true&IncludeItemTypes=Movie&Fields=Path')['Items']
            if len(items) == 1 and items[0]['Path'] == str(imported):
                break
            time.sleep(2)
        else:
            raise RuntimeError('missing Jellyfin item')
        item = items[0]['Id']
        proof = playback_proof(expected, jellyfin(f'/Videos/{item}/stream?Static=true', raw=True))
        return dict(proof, item=item, job=job['downloadJobId'], title=job['title']['id'])


def run(*, rehearsal=False):
    verify_vpn()
    state = Path('/var/lib/media-rehearsal' if rehearsal else '/var/lib/media-fixture')
    verify_storage(state)
    start = int(time.time())
    day = start // 86400 * 86400
    # A permanent claim is safer than repeating an ambiguous submission.
    # A repair rehearsal cannot replace a failed day's request or earn credit.
    name = f'rehearsal-{time.time_ns()}' if rehearsal else str(day)
    claim = state / f'{name}.started'
    if claim.exists() or (state / f'{name}.json').exists():
        raise RuntimeError('daily request already claimed')
    with tempfile.TemporaryDirectory(dir=state) as tmp:
        os.environ["TMPDIR"] = tmp
        proof = exercise(Path(tmp), claim)
    if Path(tmp).exists():
        raise RuntimeError('fixture cleanup incomplete')
    finished = int(time.time())
    tmpfile = state / f'{name}.pending'
    tmpfile.write_text(json.dumps(dict(started=start, finished=finished, **proof)))
    tmpfile.replace(state / f'{name}.json')


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--rehearsal', action='store_true')
    run(rehearsal=parser.parse_args().rehearsal)
