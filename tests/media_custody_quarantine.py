"""Check-only logical quarantine. No controller action, move or library unlink."""
from contextlib import closing
import os
from pathlib import Path
import runpy
import sqlite3
import uuid

from activation import require_maintenance
from custody import jellyfin_target, parent_scope, require_idle
from media_custody_native import DATABASE, readback


visibility = runpy.run_path('/probe/media-custody-visibility.py')


def binding(db, jellyfin, descriptor, item):
    target = jellyfin_target(db, jellyfin, str(uuid.UUID(item)).upper())
    stat = os.fstat(descriptor)
    assert stat.st_nlink == 1 and stat.st_dev == target['device'] and stat.st_ino == target['inode']
    assert stat.st_size == target['binding']['size'] and stat.st_mtime_ns == target['modified']
    scope = target['binding']['scope']
    require_idle(db, scope)
    parent_scope(db, scope)
    return target


def set_monitor(native, scope, desired):
    require_maintenance(native.graphql('{acquisitionSettings{enabled} activeJobRuns{__typename}}'))
    result = native.mutate('setEpisodeMonitored', 'SetEpisodeMonitoredInput',
                           dict(episodeId=scope['episodeId'], monitored=desired), 'id monitored')
    assert result == dict(id=scope['episodeId'], monitored=desired)
    assert readback(native) is desired


def verify_hold(admin, native, path, item):
    assert path.resolve(strict=True).is_relative_to('/probe/tv')
    denied, _ = visibility['viewer'](admin, 'viewer', dict(EnableContentDeletion=False))
    actor, user = visibility['viewer'](admin, 'owner', dict(EnableContentDeletion=True))
    url = '/Items/' + item
    policy_url = f'/Users/{user}/Policy'
    original_policy = admin.api('/Users/' + user)['Policy']
    assert denied.api(url)['CanDelete'] is False
    assert actor.api(url)['CanDelete'] is True
    assert readback(native) is True
    print('Real Jellyfin policy: viewer denied, owner authorized for this episode', flush=True)
    with (closing(sqlite3.connect('file:' + DATABASE + '?mode=ro', uri=True)) as db,
          closing(sqlite3.connect('file:/probe/data/data/jellyfin.db?mode=ro', uri=True)) as jellyfin,
          open(path, 'rb', opener=lambda p, flags: os.open(p, flags | os.O_NOFOLLOW)) as pinned):
        preview = binding(db, jellyfin, pinned.fileno(), item)
        scope = preview['binding']['scope']
        assert scope == dict(titleId='fixture', libraryId='series_default_library', episodeId='episode')
        assert preview['path'] == str(path)
        original = pinned.read()
        metadata = admin.api(url)
        tag = 'hold-' + uuid.uuid4().hex
        # Only a fresh, disposable admin and synthetic account in this sandbox.
        # Jellyfin delete permission alone does not confer Scryer authority.
        assert actor.api(url)['CanDelete'] is True and admin.api(url)['CanDelete'] is True
        # Non-destructive snapshot of the authorized descriptor, never a second
        # pathname lookup or a hardlink back into the library.
        vault = Path("/probe/held")
        vault.mkdir(mode=0o700)
        snapshot = vault / "episode.mp4"
        with snapshot.open("xb") as destination:
            destination.write(original)
        assert snapshot.stat().st_ino != preview["inode"] and snapshot.read_bytes() == original
        assert binding(db, jellyfin, pinned.fileno(), item) == preview
        set_monitor(native, scope, False)
        admin.api(url, dict(metadata, Tags=[*metadata.get('Tags', []), tag]))
        admin.api(policy_url, dict(original_policy, BlockedTags=[*original_policy['BlockedTags'], tag]))
        assert tag in admin.api(url)['Tags']
        query = '/Items?Recursive=true&IncludeItemTypes=Episode'
        assert actor.api(query)['Items'] == []
        assert [i['Id'] for i in denied.api(query)['Items']] == [item]
        assert binding(db, jellyfin, pinned.fileno(), item) == preview
        assert readback(native) is False and path.read_bytes() == original
        info = visibility['play'](actor, item, info=True)
        stream = visibility['play'](actor, item)
        assert info == 404
        assert stream in (200, 403, 404), stream
        print(f'Catalog hidden only for owner; playback info={info}, stream HTTP={stream}; monitored=false', flush=True)
        # Explicit administrator re-request of this exact scope, not a timeout,
        # scan, file reappearance, or an inferred playback preference.
        assert admin.api(url)['CanDelete'] is True
        assert binding(db, jellyfin, pinned.fileno(), item) == preview
        set_monitor(native, scope, True)
        admin.api(policy_url, original_policy)
        admin.api(url, metadata)
        assert tag not in admin.api(url)['Tags']
        assert [i['Id'] for i in actor.api(query)['Items']] == [item]
        assert visibility['play'](actor, item) == 200
        assert binding(db, jellyfin, pinned.fileno(), item) == preview
        assert path.read_bytes() == original and not Path('deletion-events.json').exists()
        print(f'Explicit native re-request restored monitoring and visibility; same inode and {len(original)} bytes')
