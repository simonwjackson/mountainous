"""Offline tag, admin visibility, restart and undo through the retained API key interface."""
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import time
import uuid
from urllib.parse import quote


def verify(client, process, a, b):
    orphan = runpy.run_path('media-custody-orphan.py') if Path('media-custody-orphan.py').exists() else None
    helpers = runpy.run_path('media-custody-visibility.py')
    admin, _ = client.setup(process)
    observer, user = helpers['viewer'](client, 'observer', dict(BlockedTags=['existing']))
    title = "It's Always Sunny in Philadelphia"
    tv = Path('/probe/tv')
    old, new = [root / title / 'Season 01/First S01E01.mp4' for root in (tv, tv / 'family')]
    sibling = (new if orphan else old).with_name('First S01E02.mp4')
    old3, new3 = [file.with_name('First S01E03.mp4') for file in (old, new)]
    for source, target in ((a, old), (b, new), (a, sibling), (a, old3), (b, new3)):
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        (target.parent.parent / 'tvshow.nfo').write_text(f'<tvshow><title>{title}</title></tvshow>')
        number = int(target.stem[-1])
        target.with_suffix('.nfo').write_text(f'<episodedetails><title>First {number}</title><plot>Keep me</plot>'
                                             f'<tag>keep</tag><uniqueid type="tvdb">99{number}</uniqueid></episodedetails>')
    for name, directory in [('legacy', old.parent.parent), ('family', tv / 'family')]:
        client.api(f'/Library/VirtualFolders?name={name}&collectionType=tvshows&paths={quote(str(directory))}&refreshLibrary=false',
                   dict(LibraryOptions=dict(EnableRealtimeMonitor=False)))
    rows = client.scan(5)
    x, y, z = [rows[str(f)] for f in (old, new, sibling)]
    w, v = rows[str(old3)], rows[str(new3)]
    keys = {x: 'old', y: 'new', z: 'sibling', w: 'old3', v: 'new3'}
    for viewer in (admin, user):
        for i, key in enumerate(keys, 1):
            client.history(key, viewer, dict(ItemId=key, PlayCount=i, PlaybackPositionTicks=i*900000000, Played=False))
    metadata = {key: client.api('/Items/' + key) for key in keys}
    assert 'keep' in metadata[x]['Tags'] and metadata[x]['Overview'] == 'Keep me'
    history = helpers['snapshot']()
    assert len(history) == 20
    client.api('/Auth/Keys?app=test', {})
    token = client.api('/Auth/Keys')['Items'][0]['AccessToken']
    os.umask(0o077)
    config = Path('connection')
    config.write_text(json.dumps(dict(url='http://127.0.0.1:8096', api_key=token)))
    before = Path('before.json')
    audit = dict(stale=[], disk={}, files={}, episodes={}, titles={
        't': dict(name=title, folder=str(new.parent.parent), facet='series', library='lib', owned=True)})
    records = runpy.run_path('media-custody-history.py')['records']
    for key, legacy, real in [('1', old, new), ('3', old3, new3)]:
        source, dest = [str(uuid.UUID(rows[str(f)])).upper() for f in (legacy, real)]
        audit['stale'].append(dict(item=source, candidate=dest, path=str(legacy),
                                   savedUserData=records(source), destinationUserData=records(dest)))
        audit['disk'][str(real)] = real.stat().st_size
        audit['files'][str(real)] = dict(valid=True, title='t', id=key, role='primary', jellyfin=[dest], episodes=[key])
        audit['episodes'][key] = dict(title='t', files=[key])
    tool = runpy.run_path('media-custody-sunny.py')

    def call(*args, fail=False):
        Path('audit').write_text(json.dumps(audit))
        options = ['--database', '/probe/data/data/jellyfin.db', '--config', 'connection', '--backup', str(before)]
        if '--undo' not in args:
            options += ['--series', metadata[x]['SeriesId'], '--audit', 'audit', '--admin', admin,
                        '--item', x, '--item', w, '--user', admin, '--user', user]
        try:
            result = tool["main"](options + list(args), tv)
        except (ValueError, BlockingIOError):
            if fail:
                return
            raise
        assert bool(result) != fail
        return result

    call(fail=True)  # existing media
    old.rename('/probe/retired.mp4')
    call(fail=True)  # metadata sidecar
    old.with_suffix('.nfo').rename('/probe/retired.nfo')
    call(fail=True)  # second episode still present
    old3.rename('/probe/retired3.mp4')
    old3.with_suffix('.nfo').rename('/probe/retired3.nfo')
    audit['episodes']['3']['files'].append('competitor')
    call(fail=True)
    audit['episodes']['3']['files'].pop()
    audit['titles']['t']['owned'] = False
    call(fail=True)
    audit['titles']['t']['owned'] = True
    if orphan:
        orphan['detach'](client)
        call(fail=True)  # directory still exists
        old.parent.parent.rename('/probe/retired-series')
        unchanged = orphan['snapshot'](tv)
        orphan['scope_checks'](tool, call, before, config, [x, w])
    plan = call()
    assert not before.exists()
    call('--apply', 'bad-digest', fail=True)
    with config.open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        call('--apply', plan['digest'], fail=True)
    assert not before.exists()
    posts = []
    original_connect = tool['main'].__globals__['connect']

    def count_writes(settings):
        request = original_connect(settings)

        def counted(path, body=None):
            if body is not None:
                posts.append(path)
            return request(path, body)
        return counted

    tool['main'].__globals__['connect'] = count_writes
    call('--apply', plan['digest'])
    assert posts == ['/Items/' + x, '/Items/' + w, '/Users/' + admin + '/Policy', '/Users/' + user + '/Policy']
    image = json.loads(before.read_text())
    assert before.stat().st_mode & 0o777 == 0o600 and token not in before.read_text()
    assert len(image['receipts']) == 2
    for receipt, stale in zip(image['receipts'], audit['stale']):
        assert receipt['savedUserData'] == stale['savedUserData']
        assert receipt['destinationUserData'] == stale['destinationUserData']
    live = {'new', 'sibling', 'new3'}

    def hidden():
        for viewer in (client, observer):
            helpers['check']('filtered', viewer, keys, live, live)
        for key, original in image['users'].items():
            assert client.api('/Users/' + key)['Policy'] == dict(original, BlockedTags=[*original['BlockedTags'], image['tag']])
        assert helpers['snapshot']() == history
        assert not old.with_suffix('.nfo').exists()

    hidden()
    if orphan:
        assert orphan['snapshot'](tv) == unchanged
        process.terminate()
        process.wait(10)
    else:
        scan_and_restore(client, process, hidden, records, (x, w), (y, v, z))
    with server(client, process.args):
        hidden()
        current = client.api('/Users/' + user)['Policy']
        client.api('/Users/' + user + '/Policy', dict(current, BlockedTags=[*current['BlockedTags'], 'later']))
        call('--undo')
        call('--undo')
        for key in keys:
            assert tool['metadata'](client.api('/Items/' + key)) == tool['metadata'](metadata[key]), key
        for viewer in (client, observer):
            helpers['check']('restored', viewer, keys, set(keys.values()), live)
        assert helpers['snapshot']() == history
        assert len(posts) == 8
        if orphan:
            assert orphan['snapshot'](tv) == unchanged
        assert client.api('/Users/' + user)['Policy']['BlockedTags'] == ['existing', 'later']
        print('PASS: admin + viewer restart and undo; all 20 history rows stable')


def scan_and_restore(client, process, hidden, records, stale, valid):
    process.terminate()
    process.wait(10)
    # Copy only while the entire disposable server is stopped. Never touch the live DB.
    for name in ('data', 'config'):
        shutil.copytree(name, 'archive/' + name)
    with server(client, process.args):
        hidden()
        task, = [t for t in client.api('/ScheduledTasks') if t['Key'] == 'RefreshLibrary']
        client.api('/ScheduledTasks/Running/' + task['Id'], {})
        for _ in range(80):
            time.sleep(0.25)
            if not any(map(records, stale)) and client.api('/ScheduledTasks/' + task['Id'])['State'] == 'Idle':
                break
        assert not any(map(records, stale))
        assert all(len(records(k)) == 4 for k in valid)
        print('RefreshLibrary removed 8/8 stale rows despite the blocked tag', flush=True)
    for name in ('data', 'config'):
        Path(name).rename('scanned-' + name)
        shutil.copytree('archive/' + name, name)


@contextmanager
def server(client, command):
    with subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT) as restarted:
        try:
            for _ in range(80):
                try:
                    if client.api('/System/Info/Public').get('StartupWizardCompleted'):
                        break
                except (ConnectionError, RuntimeError):
                    pass
                time.sleep(0.25)
            else:
                raise RuntimeError('restart failed')
            yield
        finally:
            restarted.terminate()
            try:
                restarted.wait(6)
            except subprocess.TimeoutExpired:
                restarted.kill()


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    modules = tests.parent / 'modules'
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](__file__, [
        tests / 'media-custody-history.py', tests / 'media-custody-visibility.py', modules / 'media-custody-sunny.py', modules / 'media-custody-reconcile.py'])
