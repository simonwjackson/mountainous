"""Opt-in, explicit absent Sunny episodes. Default GET-only. Require exclusive maintenance for writes."""
import argparse
from contextlib import closing
import sqlite3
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


def safe_to_edit(api, path, replacement, root):
    # Jellyfin can rewrite pre-existing local metadata on an item POST.
    for suffix in ('.nfo', '.xml'):
        absent(path.with_suffix(suffix))
    folders = api('/Library/VirtualFolders')
    locations = [(Path(location), folder) for folder in folders for location in folder['Locations']]
    matches = [folder for location, folder in locations if location in path.parents]
    if matches:
        require(len(matches) == 1 and not matches[0]['LibraryOptions'].get('MetadataSavers'), 'metadata saver')
    else:
        # A removed root has no authoritative saver configuration. Only allow
        # the verified owner insertion when even the old series directory is gone.
        legacy = root / path.relative_to(root).parts[0]
        owner = root / replacement.relative_to(root).parts[0]
        require(sunny(legacy.name) and owner.name in ('simon', 'family', 'laure')
                and replacement == owner / path.relative_to(root), 'detached path')
        absent(legacy)
        require(not any(legacy == loc or legacy in loc.parents for loc, _ in locations), 'nested root')
        active = [(loc, f['CollectionType']) for loc, f in locations if loc in replacement.parents]
        require(active == [(owner, 'tvshows')] and replacement.resolve(strict=True) == replacement
                and replacement.is_file(), 'detached replacement')
        require(all(not f['LibraryOptions'].get('MetadataSavers') for f in folders), 'detached saver')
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
    ids = [UUID(key).hex for key in args.item]
    require(ids and len(set(ids)) == len(ids), 'unique episodes')
    receipts = [prepare(api, admin, audit, root, key) for key in ids]
    require(len({r['original']['Path'] for r in receipts}) == len(ids), 'duplicate path')
    for receipt in receipts:
        receipt['snapshot'] = snapshot(args.database, receipt['original'])
    return dict(server=server, admin=admin, users=users, receipts=receipts)


def file_proof(path):
    require(path.is_absolute() and path.resolve(strict=True) == path, 'image alias')
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as stream:
        info = os.fstat(stream.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_size > 0, 'invalid image')
        sha = hashlib.file_digest(stream, 'sha256').hexdigest()
        final = path.lstat()
        require(os.path.samestat(info, final) and info.st_size == final.st_size
                and info.st_mtime_ns == final.st_mtime_ns and info.st_ctime_ns == final.st_ctime_ns,
                'image changed during read')
        return dict(sha256=sha, dev=info.st_dev, ino=info.st_ino, size=info.st_size,
                    mtime=info.st_mtime_ns, ctime=info.st_ctime_ns)


def snapshot(database, row):
    key = str(UUID(row['Id'])).upper()
    with closing(sqlite3.connect(database.resolve(strict=True).as_uri() + '?mode=ro', uri=True, timeout=3)) as db:
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('BEGIN')
        base = dict(db.execute('SELECT * FROM BaseItems WHERE Id=?', (key,)).fetchone())
        images = [dict(r) for r in db.execute('SELECT * FROM BaseItemImageInfos WHERE ItemId=?', (key,))]
    require(base['Path'] == row['Path'] and base.pop('Tags') == '|'.join(row['Tags']), 'stored metadata drift')
    saved = base.pop('DateLastSaved').replace(' ', 'T') + 'Z'
    require(json.loads(base['Data'])['DateLastSaved'] == saved, 'inconsistent save timestamp')
    base['Data'], count = re.subn(r'"DateLastSaved":"' + re.escape(saved) + '"',
                                  '"DateLastSaved":null', base['Data'])
    require(count == 1, 'ambiguous save timestamp')
    # Keep opaque SQLite blobs distinct from text while binding every other field.
    result = dict(base=hashlib.sha256(repr(base).encode()).hexdigest(), image=None)
    if not images:
        require(not row['ImageTags'] and not row['ImageBlurHashes'] and not row['BackdropImageTags'], 'missing image')
        return result
    image, = images
    require(image['ImageType'] == 0 and image['Width'] > 0 and image['Height'] > 0, 'unsupported artwork')
    image['Blurhash'] = image['Blurhash'].decode('ascii')
    require(image['Blurhash'] and row['ImageBlurHashes']['Primary'][row['ImageTags']['Primary']] == image['Blurhash'],
            'image hash mismatch')
    proof = file_proof(Path(image['Path']))
    seconds, nanos = divmod(proof['mtime'], 10**9)
    stamp = time.strftime('%Y-%m-%d %H:%M:%S', time.gmtime(seconds))
    disk = (stamp + f'.{nanos // 100:07d}').rstrip('0').rstrip('.')
    modified = image['DateModified']
    require(modified == disk or (not nanos and re.fullmatch(re.escape(stamp) + r'\.\d{1,7}', modified)),
            'unexpected image timestamp')
    result.update(image=image, proof=proof, disk=disk)
    return result


def verify_edit(expected, actual, before, after):
    # The image row is reinserted on edit. Only a fractional database time
    # falling to the same whole UTC second on disk can re-key Primary.
    adjusted = dict(before)
    if before['image']:
        old, new = before['image'], after['image']
        require(new and new['DateModified'] == before['disk'], 'image time not normalized')
        adjusted['image'] = dict(old, Id=new['Id'], DateModified=new['DateModified'])
        if old['DateModified'] != new['DateModified']:
            prior, current = expected['ImageTags']['Primary'], actual['ImageTags']['Primary']
            require(prior != current and re.fullmatch('[a-f0-9]{32}', current), 'invalid cache key')
            hashes = expected['ImageBlurHashes']['Primary'].copy()
            require(hashes.get(prior) == old['Blurhash'], 'primary binding mismatch')
            require(current not in hashes, 'primary cache key collision')
            hashes[current] = hashes.pop(prior)
            expected = dict(expected, ImageTags=dict(expected['ImageTags'], Primary=current),
                            ImageBlurHashes=dict(expected['ImageBlurHashes'], Primary=hashes))
    require(adjusted == after and metadata(actual) == metadata(expected)
            and actual.get('UserData') == expected.get('UserData'), 'metadata verification')


def prepare(api, admin, audit, root, key):
    original = item(api, key, admin)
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
    safe_to_edit(api, path, real, root)
    require(not any(t.lower().startswith('custody-sunny-') for t in original['Tags']), 'already tagged')
    require(UUID(key) == UUID(original['Id']), 'item mismatch')
    for name, target in [('savedUserData', old), ('destinationUserData', new)]:
        rows = stale[name]
        require(all(row['ItemId'] == target['item'] for row in rows), 'history mismatch')
        require(len({(row['UserId'], row['CustomDataKey']) for row in rows}) == len(rows), 'duplicate history')
    return dict(original=original, new=new, savedUserData=stale['savedUserData'],
                destinationUserData=stale['destinationUserData'],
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


def episode(api, state, receipt, root, database, undo):
    original = receipt['original']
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
        new = receipt['new']
        require(identity(item(api, new['item'], state['admin'])) == new, 'replacement drift')
        real = Path(new['path'])
        info = real.stat()
        require(real.resolve(strict=True) == real and stat.S_ISREG(info.st_mode)
                and info.st_size == receipt['binding']['bytes']
                and [info.st_dev, info.st_ino, info.st_mtime_ns] == receipt['inode'], 'replacement changed')
        tags = [*current['Tags'], tag]
    safe_to_edit(api, path, Path(receipt['new']['path']), root)
    require(item(api, current['Id'], state['admin']) == current, 'metadata drift')
    absent(path)
    before = snapshot(database, current)
    if not undo:
        require(before == receipt['snapshot'], 'storage drift')
    expected = dict(current, Tags=tags)
    api('/Items/' + UUID(current['Id']).hex, expected)
    actual = item(api, current['Id'], state['admin'])
    safe_to_edit(api, path, Path(receipt['new']['path']), root)
    verify_edit(expected, actual, before, snapshot(database, actual))


def scope(api, database, state, applied=False):
    # /Items?Recursive=true can silently omit detached records. Independently
    # verify the controller view and the complete, unfiltered DB linkage.
    receipts = state.get('receipts', [state])
    expected = {UUID(r['original']['Id']).hex: r['original']['Path'] for r in receipts}
    require(len(expected) == len(receipts), 'duplicate receipt')
    tag = state.get('tag')
    wanted = set(expected) if applied else set()
    shown = set()
    tagged = set()
    for series in state.get('series') or {r['original']['SeriesId'] for r in receipts}:
        response = api(f"/Shows/{UUID(series).hex}/Episodes?userId={UUID(state['admin']).hex}&fields=Tags,Path")
        require(len(response['Items']) == response['TotalRecordCount'], 'incomplete episode listing')
        for row in response['Items']:
            key = UUID(row['Id']).hex
            if key in expected:
                require(row['Path'] == expected[key], 'controller path drift')
                shown.add(key)
            if tag and tag in row['Tags']:
                tagged.add(key)
    require(shown == set(expected) and tagged == wanted, 'controller scope mismatch')

    with closing(sqlite3.connect(database.resolve(strict=True).as_uri() + '?mode=ro', uri=True, timeout=3)) as db:
        db.execute('PRAGMA query_only=ON')
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('BEGIN')
        for key, path in expected.items():
            rows = db.execute('SELECT Path,Type FROM BaseItems WHERE Id=?', (str(UUID(key)).upper(),)).fetchall()
            require(rows == [(path, reconcile['EPISODE'])], 'database path drift')
        if tag:
            # 10.11.6 stores tag values as type 4. Check both representations;
            # a substring collision in the serialized list is a conservative veto.
            mapped = [UUID(key).hex for key, in db.execute('''
                SELECT m.ItemId FROM ItemValues v JOIN ItemValuesMap m USING(ItemValueId)
                WHERE v.Type=4 AND v.Value=? COLLATE NOCASE''', (tag,))]
            direct = {UUID(key).hex for key, in db.execute(
                'SELECT Id FROM BaseItems WHERE instr(lower(Tags),?) > 0', (tag,))}
            require(len(mapped) == len(wanted) and set(mapped) == direct == wanted, 'database tag scope mismatch')


def main(argv, root=Path('/srv/range/media/tv')):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', default=CONFIG, type=Path)
    parser.add_argument('--database', type=Path, required=True)
    parser.add_argument('--series', type=UUID)
    parser.add_argument('--audit', type=Path)
    parser.add_argument('--admin')
    parser.add_argument('--user', action='append')
    parser.add_argument('--item', action='append')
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
                    and all(state['tag'] not in p['BlockedTags'] for p in state['users'].values()), 'wrong backup')
            # Accept private receipts from the original single-item tool too.
            receipts = state['receipts'] if 'receipts' in state else [state]
            require(receipts, 'empty backup')
            for receipt in receipts:
                identity(receipt['original'])
                require(state['tag'] not in receipt['original']['Tags'], 'invalid receipt')
            policies(api, state, True)  # Restore admin visibility before fetching the DTO.
            for receipt in receipts:
                episode(api, state, receipt, root, args.database, True)
            scope(api, args.database, state)
            return dict(undone=True)
        state = plan(api, args, root, info['Id'])
        if args.series:
            state['series'] = [args.series.hex]
        if args.apply is None:
            scope(api, args.database, state)
            return dict(digest=digest(state), users=len(state['users']),
                        items=[dict(path=r['original']['Path'], replacement=r['new']['path'])
                               for r in state['receipts']])
        require(args.apply == digest(state), 'plan changed')
        # A new marker for every run prevents a stale receipt undoing a later application.
        state['tag'] = 'custody-sunny-' + uuid4().hex
        scope(api, args.database, state)
        save(args.backup, state)
        for receipt in state['receipts']:
            episode(api, state, receipt, root, args.database, False)
        scope(api, args.database, state, applied=True)
        policies(api, state, False)
        return dict(applied=True)


if __name__ == '__main__':
    try:
        print(json.dumps(main(sys.argv[1:])))
    except Exception:
        sys.exit('Refused or incomplete. If a before-image exists, inspect privately before undo.')
