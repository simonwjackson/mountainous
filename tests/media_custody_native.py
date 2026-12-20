import json
import os
import sqlite3
import secrets
import subprocess
import time
from contextlib import contextmanager
from pathlib import Path
from common import Scryer


@contextmanager
def running(password):
    path = Path('/probe/password')
    path.write_text(password)
    process = subprocess.Popen(['scryer', '--data-dir', '/probe/scryer'], stdout=subprocess.DEVNULL,
        stderr=subprocess.STDOUT, env=dict(os.environ, SCRYER_BIND='127.0.0.1:8080', SCRYER_ADMIN_USERNAME='admin',
        SCRYER_ADMIN_PASSWORD_FILE=str(path), SCRYER_AUTH_ENABLED='true', SCRYER_DISABLE_SELF_UPGRADE='1'))
    try:
        for _ in range(60):
            if process.poll() is not None:
                raise RuntimeError('Scryer stopped')
            try:
                Scryer().graphql('{__typename}')
                break
            except (ValueError, OSError):
                time.sleep(.25)
        client = Scryer()
        result = client.mutate('login', 'LoginInput', dict(username='admin', password=password), 'token passwordChangeRequired')
        client.key = result['token']
        if result['passwordChangeRequired']:
            client.key = client.mutate('completeRequiredPasswordChange', 'CompleteRequiredPasswordChangeInput',
                                       dict(password=NEXT), 'token')['token']
        selection = ('enabled sameTierMinDelta pollIntervalSeconds walkIntervalSeconds '
                     'longTailBackfillMaxScopesPerCycle longTailReconvergeDays')
        value = client.graphql('query{acquisitionSettings{' + selection + '}}')['acquisitionSettings']
        value['enabled'] = False
        client.mutate('updateAcquisitionSettings', 'UpdateAcquisitionSettingsInput', value, 'enabled')
        assert not client.graphql('{acquisitionSettings{enabled}}')['acquisitionSettings']['enabled']
        yield client
    finally:
        process.terminate()
        process.wait(8)


NEXT = secrets.token_urlsafe(36)


DATABASE = '/probe/scryer/scryer.db'


def seed(file):
    with running(secrets.token_urlsafe(36)) as api:
        api.mutate('updateMediaSettings', 'UpdateMediaSettingsInput', dict(scope='SERIES', libraryPath='/probe/tv',
                   renameEnabled=False, importMode='HARDLINK_OR_COPY'), 'libraryPath')
    # Seed the synthetic catalog only while the private process is stopped.
    # Neither app can look up metadata in this network namespace.
    with sqlite3.connect('file:' + DATABASE + '?mode=rw', uri=True) as db:
        db.executescript('''
            PRAGMA foreign_keys=ON;
            INSERT INTO titles(root_folder_id,id,name,facet,library_id,folder_path,monitored,created_at)
              VALUES ((SELECT id FROM library_roots WHERE path='/probe/tv'),'fixture','Local Signals','series','series_default_library','/probe/tv/Local Signals',1,'2026-01-01T00:00:00Z');
            INSERT INTO collections(id,title_id,collection_type,collection_index,monitored,created_at)
              VALUES ('season','fixture','season','1',1,'2026-01-01T00:00:00Z');
            INSERT INTO episodes(id,title_id,collection_id,episode_type,monitored,season_number,episode_number,tvdb_id,created_at)
              VALUES ('episode','fixture','season','standard',1,'1','1','987654321','2026-01-01T00:00:00Z');
        ''')
        db.execute('''INSERT INTO media_files(id,title_id,file_path,size_bytes,role,created_at)
              VALUES ('file','fixture',?,?,'primary','2026-01-01T00:00:00Z')''', (str(file),file.stat().st_size))
        db.execute("INSERT INTO file_episode_map(file_id,episode_id,role) VALUES ('file','episode','primary')")
    db.close()


def readback(api):
    title = api.graphql('{title(id:"fixture"){monitored collections{monitored episodes{id monitored}}}}')['title']
    [season] = title['collections']
    [episode] = season['episodes']
    assert title['monitored'] and season['monitored'] and episode['id'] == 'episode'
    return episode['monitored']


class Boundary:
    """Observe suspension synchronously before forwarding the real ready frame."""
    def __init__(self, connection, server):
        self.socket = connection
        self.server = server
        self.settimeout = connection.settimeout
        self.makefile = connection.makefile

    def sendall(self, data):
        if data == b'ready\n':
            assert readback(self.server.api) is False
            assert self.server.path.is_file()
            assert len(json.loads(Path('deletion-holds.json').read_text())) == 1
            self.server.events.append('suspended')
            # Remove permission after the filter approved the request, before the controller runs.
            if self.server.revoke:
                self.server.revoke()
        self.socket.sendall(data)


def handle(connection, server):
    from contextlib import closing
    from custody import serve_episode
    from activation import require_maintenance
    require_maintenance(server.api.graphql("{acquisitionSettings{enabled} activeJobRuns{__typename}}"))
    with closing(sqlite3.connect('file:' + DATABASE + '?mode=ro', uri=True)) as db, closing(
            sqlite3.connect('file:/probe/data/data/jellyfin.db?mode=ro', uri=True)) as jellyfin:
        serve_episode(Boundary(connection, server), Path.cwd(), db, jellyfin, server.api)
