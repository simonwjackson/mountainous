"""GET-only Sunny visibility plan. Legacy undo can change actor order."""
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
from uuid import UUID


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


def safe_to_edit(api, path, replacement, root, *, alternate=False):
    # Jellyfin can rewrite pre-existing local metadata on an item POST.
    for suffix in ('.nfo', '.xml'):
        absent(path.with_suffix(suffix))
    folders = api('/Library/VirtualFolders')
    locations = [(Path(location), folder) for folder in folders for location in folder['Locations']]
    matches = [folder for location, folder in locations if location in path.parents]
    if matches:
        require(not alternate, 'alternate still attached')
        require(len(matches) == 1 and not matches[0]['LibraryOptions'].get('MetadataSavers'), 'metadata saver')
    else:
        # A removed root has no authoritative saver configuration. Only allow
        # the verified owner insertion when even the old series directory is gone.
        legacy = root / path.relative_to(root).parts[0]
        owner = root / replacement.relative_to(root).parts[0]
        require(sunny(legacy.name) and owner.name in ('simon', 'family', 'laure'), 'detached owner')
        if alternate:
            require(owner == root / 'simon' and owner / legacy.name in replacement.parents, 'alternate series')
        else:
            require(replacement == owner / path.relative_to(root), 'detached path')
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


def alternate_candidate(rows, key):
    original, = [r for r in rows if UUID(r['Id']).hex == key]
    old = identity(original)
    tvdb = old['providers'].get('tvdb')
    require(tvdb and type(old['season']) is int and old['season'] >= 0 and type(old['episode']) is int
            and old['episode'] > 0, 'missing alternate identity')
    # Do not pick the first match. Even an inaccessible duplicate vetoes this slot.
    matches = [r for r in rows if r is not original and (
        (r.get('ParentIndexNumber'), r.get('IndexNumber')) == (old['season'], old['episode'])
        or any(k.lower() == 'tvdb' and v == tvdb for k, v in r.get('ProviderIds', {}).items()))]
    current, = matches
    new = identity(current)
    require(new['providers'].get('tvdb') == tvdb and new['item'] != old['item']
            and new['season'] == old['season'] and new['episode'] == old['episode'], 'alternate mismatch')
    left, right = [{k.lower(): v for k, v in r['ProviderIds'].items()} for r in (original, current)]
    require(len(left) == len(original['ProviderIds']) and len(right) == len(current['ProviderIds'])
            and all(left[k] and left[k] == right[k] for k in left.keys() & right.keys()), 'provider conflict')
    require(original['Name'].strip() and original['Name'] == current['Name']
            and original['RunTimeTicks'] == current['RunTimeTicks'] > 0, 'alternate content mismatch')
    return current


def alternate(api, admin, audit, root, key, rows, unbound):
    original, old, stale = legacy_item(api, admin, audit, root, key)
    candidate = alternate_candidate(rows, key)
    current = item(api, candidate['Id'], admin)
    new = identity(current)
    for dto in (original, current):
        listed, = [r for r in rows if r['Id'] == dto['Id']]
        require(all(dto[k] == listed[k] for k in ('Name', 'Path', 'RunTimeTicks', 'ProviderIds',
                                                   'IndexNumber', 'ParentIndexNumber')), 'controller drift')
    require(not stale['candidate'] and not any(s['candidate'] == new['item'] for s in audit['stale']), 'reserved pair')
    path, real = Path(old['path']), Path(new['path'])
    folder = root / path.relative_to(root).parts[0]
    owner = root / 'simon' / folder.name
    require(sunny(folder.name) and owner in real.parents and '..' not in path.parts and str(path) == old['path']
            and str(real) == new['path'] and real.resolve(strict=True) == real, 'alternate path')
    absent(folder)
    safe_to_edit(api, path, real, root, alternate=True)
    title, = [t for t in audit['titles'].values() if t['folder'] == str(owner)]
    require(title['owned'] is True and title['library'] and title['facet'] == 'series' and sunny(title['name']), 'owner')
    info = real.stat()
    source, = current['MediaSources']
    require(stat.S_ISREG(info.st_mode) and source['Path'] == str(real)
            and source['Size'] == info.st_size == audit['disk'][str(real)] > 0, 'size')
    if unbound:
        require(str(real) not in audit['files'] and audit['unmanagedJellyfin'].count(str(real)) == 1, 'not unbound')
    else:
        binding = reconcile['replacement'](audit, new)
        require(binding and binding['folder'] == str(owner), 'missing Scryer binding')
    return dict(original=original, new=new, size=info.st_size, inode=[info.st_dev, info.st_ino, info.st_mtime_ns],
                alternate=dict(Tvdb=old['providers']['tvdb'], Name=current['Name'], Ticks=current['RunTimeTicks'],
                               MissingScryerBinding=unbound))


def plan(api, args, root, server):
    with private(args.audit) as stream:
        require(0 <= time.time() - os.fstat(stream.fileno()).st_mtime <= 900, 'fresh audit required')
        audit = json.load(stream)
    admin = UUID(args.admin).hex
    require(policy(api, admin)['IsAdministrator'], 'admin')
    require(not args.user or [UUID(u).hex for u in args.user] == [admin], 'only the selected admin')
    users = [admin]
    ids = [UUID(key).hex for key in args.item or []]
    extra = [key.hex for key in args.alternate]
    unbound = {key.hex for key in args.unbound}
    require(unbound <= set(extra) and ids + extra and len(set(ids + extra)) == len(ids + extra), 'unique episodes')
    receipts = [prepare(api, admin, audit, root, key) for key in ids]
    if extra:
        require(args.series, 'displayed series required')
        result = api(f'/Shows/{args.series.hex}/Episodes?userId={admin}&fields=Path,ProviderIds')
        rows = result['Items']
        require(len(rows) == result['TotalRecordCount'] == len({r['Id'] for r in rows}), 'incomplete controller')
        receipts.extend(alternate(api, admin, audit, root, key, rows, key in unbound) for key in extra)
    require(len({r['new']['item'] for r in receipts}) == len({r['new']['path'] for r in receipts})
            == len(receipts), 'replacement reused')
    require(len({r['original']['Path'] for r in receipts}) == len(receipts), 'duplicate path')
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


def legacy_item(api, admin, audit, root, key):
    original = item(api, key, admin)
    old = identity(original)
    stale, = [s for s in audit['stale'] if s['item'] == old['item']]
    require(UUID(key) == UUID(original['Id']), 'item mismatch')
    require(stale['path'] == old['path'] and old['path'] not in audit['disk'], 'audit')
    require(not any(t.lower().startswith('custody-sunny-') for t in original['Tags']), 'already tagged')
    absent(Path(old['path']))
    return original, old, stale


def prepare(api, admin, audit, root, key):
    original, old, stale = legacy_item(api, admin, audit, root, key)
    require(stale['candidate'], 'audit')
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
    safe_to_edit(api, path, real, root)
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


def undo_policies(api, state):
    for user in state['users']:
        current = policy(api, user)
        if state['tag'] not in current['BlockedTags']:
            continue
        expected = dict(current, BlockedTags=[t for t in current['BlockedTags'] if t != state['tag']])
        api('/Users/' + UUID(user).hex + '/Policy', expected)
        require(policy(api, user) == expected, 'policy verification')


def metadata(row):
    # Etag changes on POST. Never restore a playback position from a backup.
    return {k: v for k, v in row.items() if k not in ('Etag', 'UserData')}


def undo_episode(api, state, receipt, root, database):
    original = receipt['original']
    current = item(api, original['Id'], state['admin'])
    tag = state['tag']
    path = Path(original['Path'])
    require(identity(current) == identity(original), 'item drift')
    if tag not in current['Tags']:
        return
    tags = [t for t in current['Tags'] if t != tag]
    safe_to_edit(api, path, Path(receipt['new']['path']), root)
    require(item(api, current['Id'], state['admin']) == current, 'metadata drift')
    absent(path)
    before = snapshot(database, current)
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
    for receipt in receipts:
        if 'alternate' in receipt:
            current = receipt['new']
            expected[UUID(current['item']).hex] = current['path']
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
    parser.add_argument('--alternate', action='append', type=UUID, default=[])
    parser.add_argument('--unbound', action='append', type=UUID, default=[])
    parser.add_argument('--backup', type=Path)
    parser.add_argument('--digest')
    action = parser.add_mutually_exclusive_group()
    action.add_argument('--manifest', type=Path)
    action.add_argument('--apply', help=argparse.SUPPRESS)
    action.add_argument('--undo', action='store_true')
    args = parser.parse_args(argv)
    if args.apply is not None:
        parser.error('metadata POST disabled: actor sort order loss')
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
            print('WARNING: legacy undo can change actor sort order.', file=sys.stderr)
            undo_policies(api, state)  # Restore admin visibility before fetching the DTO.
            for receipt in receipts:
                undo_episode(api, state, receipt, root, args.database)
            scope(api, args.database, state)
            return dict(undone=True)
        state = plan(api, args, root, info['Id'])
        if args.series:
            state['series'] = [args.series.hex]
        scope(api, args.database, state)
        if args.manifest:
            require(args.series and args.digest == digest(state) and len(state['receipts']) <= 512,
                    'review exact series plan')
            episodes = []
            for receipt in state['receipts']:
                old, new = receipt['original'], receipt['new']
                legacy = Path(old['Path'])
                folder = legacy.relative_to(root).parts[0]
                require(folder in ("It's Always Sunny in Philadelphia", "It's Always Sunny in Philadelphia (2005)"),
                        'unsupported legacy folder')
                absent(root / folder)
                episodes.append(dict(Old=str(UUID(old['Id'])), New=str(UUID(new['item'])), Legacy=str(legacy),
                                     Replacement=new['path'], Bytes=receipt['size'] if 'alternate' in receipt else receipt['binding']['bytes'],
                                     Season=new['season'], Number=new['episode']))
                if 'alternate' in receipt:
                    episodes[-1]['Alternate'] = receipt['alternate']
            save(args.manifest, dict(Version=1, Server=state['server'], Admin=str(UUID(state['admin'])),
                                     Series=str(args.series), Episodes=episodes))
        return dict(digest=digest(state), users=len(state['users']),
                    items=[dict(path=r['original']['Path'], replacement=r['new']['path'],
                                exception=('missing-scryer-binding' if r['alternate']['MissingScryerBinding'] else 'renamed')
                                if 'alternate' in r else None)
                           for r in state['receipts']])


if __name__ == '__main__':
    try:
        print(json.dumps(main(sys.argv[1:])))
    except Exception:
        sys.exit('Refused or incomplete. If a before-image exists, inspect privately before undo.')
