"""NixOS test guest only. The synthetic controller cannot delete a file."""
import json
from pathlib import Path
import socket
import sqlite3
import subprocess
import sys
import time
import uuid

SOCKET = '/run/media-custody.sock'
STATE = Path('/var/lib/media-pipeline')
MODE = Path('/run/fixture-mode')
RESULT = Path('/var/lib/jellyfin/result')
ITEM = 'a' * 32
FILE = Path('/probe/tv/Local Signals/Season 01/S01E01.mp4')


def peer(mode):
    if mode == "failure":
        # Child shares the service UID and cgroup, but is not its MainPID.
        subprocess.run([sys.executable, __file__, "impostor"], check=True, timeout=8)
    event = str(uuid.uuid4()).upper()
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(15)
        client.connect(SOCKET)
        with client.makefile('rb') as stream:
            try:
                client.sendall(f'{uuid.uuid4()} {uuid.UUID(ITEM)} {event}\n'.encode())
                preview = stream.readline()
            except ConnectionResetError:
                preview = b''
            if mode == 'reject':
                assert not preview, 'unexpected custody preview'
                return event
            assert preview, 'no preview'
            data = json.loads(preview)
            assert data['eventId'] == event and data['path'] == str(FILE)
            client.sendall((data['token'] + '\n').encode())
            assert stream.readline() == b'ready\n'
            if mode == 'lost':
                return event
            client.sendall(b'failure\n')
            assert stream.readline() == b'ok\n'
            return event


def control(*args):
    subprocess.run(['systemctl', *args], check=True, timeout=28)


def attempt(mode):
    MODE.write_text(mode)
    RESULT.unlink(missing_ok=True)
    control('start', 'jellyfin')
    return RESULT.read_text()


def wait(check):
    for _ in range(100):
        if check():
            return
        time.sleep(0.2)
    raise TimeoutError('recovery timer did not produce expected evidence')


def evidence(name):
    return json.loads((STATE / (name + '.json')).read_text())


def prepare():
    from media_custody_native import seed
    FILE.parent.mkdir(parents=True)
    FILE.write_bytes(b'local fixture')
    seed(FILE)
    Path('/var/lib/scryer').symlink_to('/probe/scryer')
    directory = RESULT.parent / 'data'
    directory.mkdir(parents=True)
    with sqlite3.connect(directory / 'jellyfin.db') as db:
        db.executescript('''
            CREATE TABLE BaseItems(Id,Path,Type,ParentIndexNumber,IndexNumber);
            CREATE TABLE BaseItemProviders(ItemId,ProviderId,ProviderValue);
            CREATE TABLE UserData(ItemId,UserId,PlayCount);
        ''')
        key = str(uuid.UUID(ITEM)).upper()
        db.execute("INSERT INTO BaseItems VALUES(?,?,'MediaBrowser.Controller.Entities.TV.Episode',1,1)",
                   (key, str(FILE)))
        db.execute("INSERT INTO BaseItemProviders VALUES(?,'Tvdb','987654321')", (key,))


def authorize(api):
    import common
    common.CREDENTIALS.mkdir(parents=True, exist_ok=True)
    common.protected_write(common.IDENTITY, json.dumps(dict(username='admin', password_file=str(common.PASSWORD),
                                                         api_key=api.key)))


def scenario():
    from media_custody_native import running, NEXT, DATABASE, readback
    prepare()
    control('start', 'media-custody.socket')
    # Only seed work against the stopped, synthetic datastore.
    with sqlite3.connect(DATABASE) as db:
        db.execute('''INSERT INTO pending_releases(id,wanted_item_id,title_id,release_title,release_score,
            added_at,delay_until,status) VALUES ('pending','fixture','fixture','fixture',1,
            '2026-01-01T00:00:00Z','2099-01-01T00:00:00Z','waiting')''')
    with running(NEXT) as api:
        authorize(api)
        attempt('reject')
        assert readback(api) and not list(STATE.glob('session-*.json'))
        print('Outstanding release refused before suspension', flush=True)
    with sqlite3.connect(DATABASE) as db:
        db.execute("DELETE FROM pending_releases WHERE id='pending'")
    with running(NEXT) as api:
        authorize(api)
        first = attempt('failure')
        print("Same UID child rejected while authorized peer was running", flush=True)
        assert evidence('session-' + first)['phase'] == 'failure'
        assert readback(api) and not evidence('deletion-holds')
        print('Authenticated service refusal restored monitoring', flush=True)
        lost = attempt('lost')
        assert evidence('session-' + lost)['phase'] == 'awaiting-result'
        assert not readback(api)
        control('restart', 'media-custody.socket')
        (STATE / 'deletion-holds.json').unlink()
        control('start', 'media-custody-recover.timer')
        alerts = STATE / 'custody-alerts.json'
        wait(lambda: alerts.exists() and evidence('custody-alerts') == {lost: 'review'})
        [hold] = evidence('deletion-holds')
        assert hold['eventId'] == lost
        FILE.write_bytes(b'changed fixture')
        alerts.unlink()
        wait(alerts.exists)
        assert evidence('custody-alerts') == {lost: 'review'}
        assert not readback(api) and evidence('deletion-holds') == [hold]
        attempt('reject')
        assert evidence('session-' + lost)['phase'] == 'awaiting-result'
        control("stop", "media-custody-recover.timer")
        print('Lost result held and flagged on both timer firings; stale replay denied', flush=True)


if __name__ == '__main__':
    if not Path("/etc/custody-vm-only").is_file():
        raise SystemExit("test VM only")
    if sys.argv[1] == 'peer':
        RESULT.write_text(peer(MODE.read_text()))
    elif sys.argv[1] == 'impostor':
        peer('reject')
    elif sys.argv[1] == 'run':
        scenario()
