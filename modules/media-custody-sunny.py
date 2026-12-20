"""Opt-in, one absent Sunny episode. Default GET-only. Require exclusive maintenance for writes."""
import argparse
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import runpy
import stat
import sys
import time
from urllib.parse import urlsplit
from uuid import UUID, uuid4


reconcile = runpy.run_path(str(Path(__file__).with_name('media-custody-reconcile.py')))
CONFIG = '/var/lib/media-migration/credentials/library-refresh.json'


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def private(path):
    stream = os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK))
    info = os.fstat(stream.fileno())
    if info.st_uid != os.geteuid() or info.st_mode != stat.S_IFREG | 0o600:
        stream.close()
        raise ValueError('private file required')
    return stream


def connect(config):
    url = urlsplit(config['url'])
    require(url.scheme in ('http', 'https') and url.hostname and url.username is None and not url.query
            and not url.fragment and config['api_key'], 'connection')
    transport = http.client.HTTPSConnection if url.scheme == 'https' else http.client.HTTPConnection

    def api(path, body=None):
        conn = transport(url.hostname, url.port, timeout=15)
        try:
            conn.request('GET' if body is None else 'POST', url.path.rstrip('/') + path,
                         None if body is None else json.dumps(body),
                         {'X-Emby-Token': config['api_key'], 'Content-Type': 'application/json'})
            response = conn.getresponse()
            require(response.status in (200, 204), 'Jellyfin status')
            data = response.read()
            return json.loads(data) if data else None
        finally:
            conn.close()

    return api


def sunny(value):
    return re.fullmatch(r"It['’]?s Always Sunny in Philadelphia(?: \(2005\))?", value, re.I)


def identity(row):
    require(row['Type'] == 'Episode' and sunny(row['SeriesName']) and not row.get('IndexNumberEnd'), 'series')
    providers = {key.lower(): value for key, value in row['ProviderIds'].items()
                 if key.lower() in ('tvdb', 'tmdb')}
    require(all(re.fullmatch('[1-9][0-9]*', v) for v in providers.values()), 'provider')
    return dict(item=str(UUID(row['Id'])).upper(), path=row['Path'], kind=reconcile['EPISODE'],
                season=row['ParentIndexNumber'], episode=row['IndexNumber'], providers=providers)


def absent(path):
    require(path.resolve() == path, 'alias')
    try:
        path.lstat()
    except FileNotFoundError:
        return
    raise ValueError('path present')


def safe_to_edit(api, path):
    # Jellyfin can rewrite pre-existing local metadata on an item POST.
    for suffix in ('.nfo', '.xml'):
        absent(path.with_suffix(suffix))
    libraries = [folder for folder in api('/Library/VirtualFolders')
                 if any(Path(root) in path.parents for root in folder['Locations'])]
    require(len(libraries) == 1 and not libraries[0]['LibraryOptions'].get('MetadataSavers'), 'metadata saver')
    scans = [t['State'] for t in api('/ScheduledTasks') if t['Key'] == 'RefreshLibrary']
    require(scans == ['Idle'], 'scan')


def item(api, key, admin):
    return api(f'/Items/{UUID(key).hex}?userId={UUID(admin).hex}')


def policy(api, key):
    return api('/Users/' + UUID(key).hex)['Policy']


def plan(api, args, root, server):
    with private(args.audit) as stream:
        require(0 <= time.time() - os.fstat(stream.fileno()).st_mtime <= 900, 'fresh audit required')
        audit = json.load(stream)
    admin = UUID(args.admin).hex
    require(policy(api, admin)['IsAdministrator'], 'admin')
    users = {UUID(u).hex: policy(api, u) for u in args.user}
    require(users and len(users) == len(args.user), 'explicit users')
    original = item(api, args.item, admin)
    old = identity(original)
    stale, = [s for s in audit['stale'] if s['item'] == old['item']]
    require(stale['candidate'] and stale['path'] == old['path'] and old['path'] not in audit['disk'], 'audit')
    require(sum(s['candidate'] == stale['candidate'] for s in audit['stale']) == 1, 'ambiguous')
    new = identity(item(api, stale['candidate'], admin))
    binding = reconcile['replacement'](audit, new)
    require(binding and new['item'] == stale['candidate'] and reconcile['exact'](root, old, new), 'identity')
    title = audit['titles'][binding['title']]
    path = Path(old['path'])
    real = Path(new['path'])
    require(title['facet'] == 'series' and sunny(title['name']) and sunny(path.relative_to(root).parts[0])
            and Path(binding['folder']) == root.joinpath(*real.relative_to(root).parts[:2]), 'ownership')
    require(str(path) == old['path'] and '..' not in path.parts and real.resolve(strict=True) == real, 'alias')
    info = real.stat()
    require(stat.S_ISREG(info.st_mode) and info.st_size == binding['bytes'] > 0, 'file')
    absent(path)
    safe_to_edit(api, path)
    require(not any(t.lower().startswith('custody-sunny-') for t in original['Tags']), 'already tagged')
    require(UUID(args.item) == UUID(original['Id']), 'item mismatch')
    return dict(server=server, admin=admin, users=users, original=original, new=new,
                binding=binding, inode=[info.st_dev, info.st_ino, info.st_mtime_ns])


def digest(state):
    return hashlib.sha256(json.dumps(state, sort_keys=True).encode()).hexdigest()


def save(path, state):
    with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), 'w') as stream:
        json.dump(state, stream)
        stream.flush()
        os.fsync(stream.fileno())
    parent = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(parent)
    finally:
        os.close(parent)


def policies(api, state, undo):
    for user, before in state['users'].items():
        current = policy(api, user)
        expected = dict(before, BlockedTags=[*before['BlockedTags'], state['tag']])
        if undo:
            if state['tag'] not in current['BlockedTags']:
                continue
            expected = dict(current, BlockedTags=[t for t in current['BlockedTags'] if t != state['tag']])
        else:
            require(current == before, 'policy drift')
        api('/Users/' + UUID(user).hex + '/Policy', expected)
        require(policy(api, user) == expected, 'policy verification')


def metadata(row):
    # Etag changes on POST. Never restore a playback position from a backup.
    return {k: v for k, v in row.items() if k not in ('Etag', 'UserData')}


def episode(api, state, undo):
    original = state['original']
    current = item(api, original['Id'], state['admin'])
    tag = state['tag']
    path = Path(original['Path'])
    require(identity(current) == identity(original), 'item drift')
    if undo:
        if tag not in current['Tags']:
            return
        tags = [t for t in current['Tags'] if t != tag]
    else:
        require(current == original, 'metadata drift')
        tags = [*current['Tags'], tag]
    safe_to_edit(api, path)
    require(item(api, current['Id'], state['admin']) == current, 'metadata drift')
    absent(path)
    expected = dict(current, Tags=tags)
    api('/Items/' + UUID(current['Id']).hex, expected)
    actual = item(api, current['Id'], state['admin'])
    require(metadata(actual) == metadata(expected), 'metadata verification')


def main(argv, root=Path('/srv/range/media/tv')):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', default=CONFIG, type=Path)
    parser.add_argument('--audit', type=Path)
    parser.add_argument('--admin')
    parser.add_argument('--user', action='append')
    parser.add_argument('--item')
    parser.add_argument('--backup', required=True, type=Path)
    action = parser.add_mutually_exclusive_group()
    action.add_argument('--apply', metavar='DIGEST')
    action.add_argument('--undo', action='store_true')
    args = parser.parse_args(argv)
    with private(args.config) as stream:
        fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        api = connect(json.load(stream))
        info = api('/System/Info/Public')
        require(info['Version'] == '10.11.6', 'version')
        if args.undo:
            with private(args.backup) as backup:
                state = json.load(backup)
            require(state['server'] == info['Id'] and re.fullmatch('custody-sunny-[a-f0-9]{32}', state['tag'])
                    and state['tag'] not in state['original']['Tags']
                    and all(state['tag'] not in p['BlockedTags'] for p in state['users'].values()), 'wrong backup')
            identity(state['original'])
            policies(api, state, True)  # Restore admin visibility before fetching the DTO.
            episode(api, state, True)
            return dict(undone=True)
        state = plan(api, args, root, info['Id'])
        if args.apply is None:
            return dict(digest=digest(state), users=len(state['users']),
                        path=state['original']['Path'], replacement=state['new']['path'])
        require(args.apply == digest(state), 'plan changed')
        # A new marker for every run prevents a stale receipt undoing a later application.
        state['tag'] = 'custody-sunny-' + uuid4().hex
        require(not api('/Items?Recursive=true&Tags=' + state['tag'])['TotalRecordCount'], 'tag in use')
        save(args.backup, state)
        episode(api, state, False)
        tagged = api('/Items?Recursive=true&Tags=' + state['tag'])
        require([row['Id'] for row in tagged['Items']] == [state['original']['Id']], 'scope verification')
        policies(api, state, False)
        return dict(applied=True)


if __name__ == '__main__':
    try:
        print(json.dumps(main(sys.argv[1:])))
    except Exception:
        sys.exit('Refused or incomplete. If a before-image exists, inspect privately before undo.')
