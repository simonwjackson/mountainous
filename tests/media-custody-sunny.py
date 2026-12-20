"""Offline tag, admin visibility, restart and undo through the retained API key interface."""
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
    helpers = runpy.run_path('media-custody-visibility.py')
    admin, _ = client.setup(process)
    observer, user = helpers['viewer'](client, 'observer', dict(BlockedTags=['existing']))
    title = "It's Always Sunny in Philadelphia"
    tv = Path('/probe/tv')
    old, new = [root / title / 'Season 01/First S01E01.mp4' for root in (tv, tv / 'family')]
    sibling = old.with_name('First S01E02.mp4')
    for source, target in ((a, old), (b, new), (a, sibling)):
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        (target.parent.parent / 'tvshow.nfo').write_text(f'<tvshow><title>{title}</title></tvshow>')
        number = 2 if target == sibling else 1
        target.with_suffix('.nfo').write_text(f'<episodedetails><title>First {number}</title><plot>Keep me</plot>'
                                             f'<tag>keep</tag><uniqueid type="tvdb">99{number}</uniqueid></episodedetails>')
    for name, directory in [('legacy', old.parent.parent), ('family', new.parent.parent)]:
        client.api(f'/Library/VirtualFolders?name={name}&collectionType=tvshows&paths={quote(str(directory))}&refreshLibrary=false',
                   dict(LibraryOptions=dict(EnableRealtimeMonitor=False)))
    rows = client.scan(3)
    x, y, z = [rows[str(f)] for f in (old, new, sibling)]
    keys = {x: 'old', y: 'new', z: 'sibling'}
    for viewer in (admin, user):
        for i, key in enumerate(keys, 1):
            client.history(key, viewer, dict(ItemId=key, PlayCount=i, PlaybackPositionTicks=i*900000000, Played=False))
    metadata = {key: client.api('/Items/' + key) for key in keys}
    assert 'keep' in metadata[x]['Tags'] and metadata[x]['Overview'] == 'Keep me'
    history = helpers['snapshot']()
    assert len(history) == 12
    client.api('/Auth/Keys?app=test', {})
    token = client.api('/Auth/Keys')['Items'][0]['AccessToken']
    os.umask(0o077)
    config = Path('connection')
    config.write_text(json.dumps(dict(url='http://127.0.0.1:8096', api_key=token)))
    before = Path('before.json')
    source, dest = [str(uuid.UUID(key)).upper() for key in (x, y)]
    audit = dict(stale=[dict(item=source, candidate=dest, path=str(old))], disk={str(new): new.stat().st_size},
                 files={str(new): dict(valid=True, title='t', id='f', role='primary', jellyfin=[dest], episodes=['e'])},
                 titles={'t': dict(name=title, folder=str(new.parent.parent), facet='series', library='lib', owned=True)},
                 episodes={'e': dict(title='t', files=['f'])})
    tool = runpy.run_path('media-custody-sunny.py')

    def call(*args, fail=False):
        Path('audit').write_text(json.dumps(audit))
        options = ['--config', 'connection', '--backup', str(before)]
        if '--undo' not in args:
            options += ['--audit', 'audit', '--admin', admin, '--item', x, '--user', admin, '--user', user]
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
    audit['titles']['t']['owned'] = False
    call(fail=True)
    audit['titles']['t']['owned'] = True
    plan = call()
    assert not before.exists()
    call('--apply', 'bad-digest', fail=True)
    with config.open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        call('--apply', plan['digest'], fail=True)
    assert not before.exists()
    call('--apply', plan['digest'])
    image = json.loads(before.read_text())
    assert before.stat().st_mode & 0o777 == 0o600 and token not in before.read_text()
    live = {'new', 'sibling'}

    def hidden():
        for viewer in (client, observer):
            helpers['check']('filtered', viewer, keys, live, live)
        for key, original in image['users'].items():
            assert client.api('/Users/' + key)['Policy'] == dict(original, BlockedTags=[*original['BlockedTags'], image['tag']])
        assert helpers['snapshot']() == history
        assert not old.with_suffix('.nfo').exists()

    hidden()
    process.terminate()
    process.wait(10)
    with subprocess.Popen(process.args, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT) as restarted:
        try:
            for _ in range(80):
                try:
                    if client.api('/System/Info/Public').get('StartupWizardCompleted'):
                        break
                except (ConnectionError, RuntimeError):
                    pass
                time.sleep(0.25)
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
            assert client.api('/Users/' + user)['Policy']['BlockedTags'] == ['existing', 'later']
            print('PASS: admin + viewer restart and undo; all 12 history rows stable')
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
        tests / 'media-custody-visibility.py', modules / 'media-custody-sunny.py', modules / 'media-custody-reconcile.py'])
