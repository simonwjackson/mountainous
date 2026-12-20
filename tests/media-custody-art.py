"""Detached Jellyfin 10.11.6: distinguish real artwork loss from cache re-keying."""
import os
from pathlib import Path
import runpy
import subprocess


def refused(operation):
    try:
        operation()
    except (ValueError, FileNotFoundError):
        return
    raise AssertionError('unexpected metadata change accepted')


def verify(client, process, a, b):
    admin, viewer = client.setup(process)
    tool = runpy.run_path('media-custody-sunny.py')
    snapshot, verify_edit = tool['snapshot'], tool['verify_edit']
    database = Path('/probe/data/data/jellyfin.db')
    cover = a.with_name(a.stem + '-thumb.jpg')
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-i', a, '-frames:v', '1', '-threads', '1', cover],
                   check=True, timeout=10)
    os.utime(cover, ns=(1792088379149975800,) * 2)
    for name, directory in [('legacy', 'before'), ('family', 'after')]:
        client.api(f'/Library/VirtualFolders?name={name}&collectionType=tvshows&paths=/probe/{directory}&refreshLibrary=false',
                   dict(LibraryOptions=dict(EnableRealtimeMonitor=False)))
    rows = client.scan(2)
    old = rows[str(a)]
    path = '/Items/' + old
    for uid in (admin, viewer):
        client.history(old, uid, dict(ItemId=old, PlayCount=2, PlaybackPositionTicks=900000000, Played=False))
    history = runpy.run_path('media-custody-visibility.py')['snapshot']
    saved = history()
    runpy.run_path('media-custody-orphan.py')['detach'](client)
    a.rename('/probe/retired.mp4')
    a.with_suffix('.nfo').rename('/probe/retired.nfo')
    original = client.api(path)
    os.utime(cover, ns=(1792088378000000000,) * 2)
    refused(lambda: snapshot(database, original))
    os.utime(cover, ns=(1792088379000000000,) * 2)
    expected = dict(original, Tags=['fixture'])
    before = snapshot(database, original)
    assert before['image']['DateModified'] == '2026-10-15 18:19:39.1499758'
    # Replay the previously observed normalization in memory. Never edit an item.
    prior = original['ImageTags']['Primary']
    current = 'b' * 32
    actual = dict(expected, ImageTags={'Primary': current},
                  ImageBlurHashes={'Primary': {current: before['image']['Blurhash']}})
    after = dict(before, image=dict(before['image'], DateModified=before['disk']))
    assert original['ImageTags'] != actual['ImageTags'] and before['proof'] == after['proof']
    assert after['image']['DateModified'] == '2026-10-15 18:19:39'
    verify_edit(expected, actual, before, after)

    # Extend the real DTOs with a second Primary entry, not a second image row.
    def extra(row, key, value):
        hashes = row['ImageBlurHashes']
        return dict(row, ImageBlurHashes=dict(hashes, Primary={**hashes['Primary'], key: value}))

    other = 'a' * 32
    prior, current = expected['ImageTags']['Primary'], actual['ImageTags']['Primary']
    assert other not in (prior, current)
    source = extra(expected, other, 'unrelated')
    result = extra(actual, other, 'unrelated')
    verify_edit(source, result, before, after)
    refused(lambda: verify_edit(source, extra(actual, other, 'changed'), before, after))
    refused(lambda: verify_edit(source, actual, before, after))
    refused(lambda: verify_edit(expected, result, before, after))
    refused(lambda: verify_edit(extra(source, prior, 'wrong'), result, before, after))
    collision = extra(source, current, before['image']['Blurhash'])
    refused(lambda: verify_edit(collision, result, before, after))
    print('Verified unchanged extra Primary; rejected drift, removal, addition, wrong binding and collision.')

    for field in ('sha256', 'ino', 'dev', 'mtime'):
        changed = dict(after, proof={**after['proof'], field: 'different'})
        refused(lambda: verify_edit(expected, actual, before, changed))
    for field in ('Path', 'Width', 'Height', 'ImageType', 'Blurhash', 'DateModified'):
        changed = dict(after, image={**after['image'], field: 'different'})
        refused(lambda: verify_edit(expected, actual, before, changed))
    refused(lambda: verify_edit(expected, actual, before, dict(after, base='different')))
    for field in ('Overview', 'ImageBlurHashes', 'ProviderIds'):
        refused(lambda: verify_edit(expected, {**actual, field: 'different'}, before, after))
    assert saved == history()
    cover.rename('/probe/retired.jpg')
    refused(lambda: snapshot(database, original))
    print('Verified simulated Primary cache re-key and missing file refusal.')


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](__file__, [
        tests / 'media-custody-orphan.py', tests / 'media-custody-visibility.py',
        tests.parent / 'modules/media-custody-sunny.py', tests.parent / 'modules/media-custody-reconcile.py'])
