"""Check-only Sunny S18E4–6 display proof. No connection, writes or apply path.

Trusted inputs: a private, independently reviewed tuple of Pair records (including
content hashes), its reviewed scope and the digest of a previous inspect call.
get and stream are GET-only adapters for the same user session. Only preview's
returned copy models filtering. On any exception keep the original response.
This expensive point-in-time check neither locks media nor authorizes later use.
"""
from contextlib import closing
from copy import deepcopy
from dataclasses import asdict, dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
from uuid import UUID


TITLE = "It's Always Sunny in Philadelphia"
EPISODE = 'MediaBrowser.Controller.Entities.TV.Episode'


@dataclass(frozen=True)
class Pair:
    number: int
    old: str
    new: str
    legacy: str
    replacement: str
    tvdb: str
    name: str
    old_ticks: int
    new_ticks: int
    sha256: str


@dataclass(frozen=True)
class Review:
    server: str
    admin: str
    displayed: str
    legacy_series: str
    owner_series: str
    series_tvdb: str
    pairs: tuple[Pair, ...]


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def db_id(key):
    return str(UUID(key)).upper()


def providers(row):
    ids = {k.lower(): v for k, v in row['ProviderIds'].items()}
    require(len(ids) == len(row['ProviderIds']) and all(k and v.strip() for k, v in ids.items())
            and re.fullmatch('[1-9][0-9]*', ids['tvdb']), 'provider')
    return ids


def validate(review, root):
    pairs = review.pairs
    require(tuple(p.number for p in pairs) == (4, 5, 6) and len({p.tvdb for p in pairs}) == 3, 'scope')
    require(len({p.sha256 for p in pairs}) == 3, 'reused content')
    keys = [key for p in pairs for key in (p.old, p.new)]
    require(len(set(keys)) == 6 and review.displayed in (review.legacy_series, review.owner_series), 'ids')
    for key in keys + [review.admin, review.legacy_series, review.owner_series]:
        require(UUID(key).hex == key and UUID(key).int, 'canonical id')
    require(root.is_absolute() and root.resolve(strict=True) == root, 'root')
    for p in pairs:
        require(p.name.strip() and type(p.number) is int and type(p.old_ticks) is type(p.new_ticks) is int
                and min(p.old_ticks, p.new_ticks) > 0
                and abs(p.old_ticks - p.new_ticks) * 20 <= min(p.old_ticks, p.new_ticks), 'runtime or title')
        for path, parent in ((p.legacy, root), (p.replacement, root / 'simon')):
            relative = Path(path).relative_to(parent)
            require(str(parent / relative) == path and '..' not in relative.parts and len(relative.parts) >= 2
                    and relative.parts[0] in (TITLE, TITLE + ' (2005)'), 'owner path')


def file_state(root, pair):
    legacy = root / Path(pair.legacy).relative_to(root).parts[0]
    try:
        legacy.lstat()
    except FileNotFoundError:
        pass
    else:
        raise ValueError('legacy root returned')
    real = Path(pair.replacement)
    require(real.resolve(strict=True) == real, 'alias')
    info = real.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_size > 0, 'file')
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def verify_stream(stream, pair, state):
    with os.fdopen(os.open(pair.replacement, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as local:
        info = os.fstat(local.fileno())
        require(stat.S_ISREG(info.st_mode) and (info.st_dev, info.st_ino) == state[:2], 'opened file')
        require(hashlib.file_digest(local, 'sha256').hexdigest() == pair.sha256, 'unreviewed content')
    with stream(f'/Videos/{pair.new}/stream?static=true&mediaSourceId={pair.new}') as response:
        require(response.status == 200 and response.getheader('Content-Length') == str(state[2]), 'static stream')
        require(hashlib.file_digest(response, 'sha256').hexdigest() == pair.sha256, 'stream content')


def controller(get, review, root, states):
    info, me = get('/System/Info/Public'), get('/Users/Me')
    require(info['Version'] == '10.11.6' and info['Id'] == review.server and review.server
            and me['Id'] == review.admin and me['Policy']['IsAdministrator'] is True, 'session')
    locations = [(Path(loc), f['CollectionType']) for f in get('/Library/VirtualFolders') for loc in f['Locations']]
    require(all(loc.is_absolute() and loc.resolve() == loc for loc, _ in locations), 'library alias')
    for key in {review.legacy_series, review.owner_series}:
        series = get('/Items/' + key)
        require(series['Id'] == key and series['Type'] == 'Series' and series['Name'] == TITLE
                and providers(series)['tvdb'] == review.series_tvdb, 'series')
    result = get(f'/Shows/{review.displayed}/Episodes?userId={review.admin}&fields=Path,ProviderIds')
    rows = result['Items']
    by_id = {r['Id']: r for r in rows}
    require(result['StartIndex'] == 0 and len(rows) == len(by_id) == result['TotalRecordCount'], 'incomplete')
    evidence = []
    for p, state in zip(review.pairs, states, strict=True):
        legacy = root / Path(p.legacy).relative_to(root).parts[0]
        require(not any(loc == legacy or loc in legacy.parents or legacy in loc.parents for loc, _ in locations)
                and [(loc, kind) for loc, kind in locations if loc in Path(p.replacement).parents]
                == [(root / 'simon', 'tvshows')], 'library')
        matches = [r['Id'] for r in rows if (r.get('ParentIndexNumber'), r.get('IndexNumber')) == (18, p.number)
                   or any(k.lower() == 'tvdb' and v == p.tvdb for k, v in r['ProviderIds'].items())]
        require(len(matches) == 2 and set(matches) == {p.old, p.new}, 'ambiguous controller')
        for key, path, series, ticks in ((p.old, p.legacy, review.legacy_series, p.old_ticks),
                                         (p.new, p.replacement, review.owner_series, p.new_ticks)):
            dto = get(f'/Items/{key}?userId={review.admin}')
            expected = dict(Id=key, Path=path, SeriesId=series, SeriesName=TITLE, ServerId=review.server,
                            Type='Episode', ParentIndexNumber=18, IndexNumber=p.number, Name=p.name, RunTimeTicks=ticks)
            for row in (dto, by_id[key]):
                require(all(row[k] == v for k, v in expected.items()) and row.get('IndexNumberEnd') is None
                        and providers(row) == providers(dto) and providers(row)['tvdb'] == p.tvdb, 'identity')
            evidence.append(providers(dto))
        left, right = evidence[-2:]
        require(all(left[k] == right[k] for k in left.keys() & right.keys()), 'provider conflict')
        # The second detail lookup is the reviewed replacement, never the stale item.
        source, = dto['MediaSources']
        require(source['Protocol'] == 'File' and source['IsRemote'] is False and source['Id'] == p.new
                and source['Path'] == p.replacement and source['Size'] == state[2]
                and source['RunTimeTicks'] == p.new_ticks, 'source')
    return result, evidence


def stored(database, review):
    histories, identities = [], []
    with closing(sqlite3.connect(database.resolve(strict=True).as_uri() + '?mode=ro', uri=True, timeout=3)) as db:
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('BEGIN')
        for p in review.pairs:
            # Include inaccessible competitors, detached records and path collisions.
            rows = db.execute('''SELECT Id,Path,SeriesId,Name,RunTimeTicks,Type,ParentIndexNumber,IndexNumber
                FROM BaseItems b WHERE Path IN (?,?) OR (Type=? AND (
                  (ParentIndexNumber=18 AND IndexNumber=? AND (SeriesName=? OR SeriesId IN (?,?))) OR
                  EXISTS (SELECT 1 FROM BaseItemProviders WHERE ItemId=b.Id AND lower(ProviderId)='tvdb'
                          AND ProviderValue=?)))''', (p.legacy, p.replacement, EPISODE, p.number, TITLE,
                                                     db_id(review.legacy_series), db_id(review.owner_series), p.tvdb))
            expected = {(db_id(key), path, db_id(series), p.name, ticks, EPISODE, 18, p.number)
                        for key, path, series, ticks in ((p.old, p.legacy, review.legacy_series, p.old_ticks),
                                                        (p.new, p.replacement, review.owner_series, p.new_ticks))}
            require(set(map(tuple, rows)) == expected, 'database scope')
            for key in (db_id(p.old), db_id(p.new)):
                ids = db.execute('SELECT lower(ProviderId),ProviderValue FROM BaseItemProviders WHERE ItemId=?',
                                 (key,)).fetchall()
                identity = dict(ids)
                require(len(ids) == len(identity) and identity['tvdb'] == p.tvdb, 'stored providers')
                identities.append(identity)
                history = [dict(r) for r in db.execute('SELECT * FROM UserData WHERE ItemId=? ORDER BY UserId,CustomDataKey',
                                                       (key,))]
                keys = [(r['UserId'], r['CustomDataKey']) for r in history]
                require(len(set(keys)) == len(keys) and all(isinstance(x, str) for k in keys for x in k), 'history')
                histories.append(history)
    return histories, identities


def _inspect(get, stream, database, root, review):
    validate(review, root)
    states = [file_state(root, p) for p in review.pairs]
    require(len({s[:2] for s in states}) == 3, 'reused file')
    before = stored(database, review)
    original, identity = controller(get, review, root, states)
    require(identity == before[1], 'database providers')
    for pair, state in zip(review.pairs, states, strict=True):
        verify_stream(stream, pair, state)
    result, renewed = controller(get, review, root, states)
    require((original, identity) == (result, renewed) and before == stored(database, review), 'drift')
    require(states == [file_state(root, p) for p in review.pairs], 'media changed')
    proof = json.dumps([asdict(review), str(root), states, before], sort_keys=True)
    return hashlib.sha256(proof.encode()).hexdigest(), result, states, before[0]


def inspect(get, stream, database, root, review):
    return _inspect(get, stream, database, root, review)[:2]


def preview(get, stream, database, root, review, approved_digest, *, start=0, limit=None):
    require(type(start) is int and start >= 0 and (limit is None or type(limit) is int and limit >= 0), 'page')
    digest, result = inspect(get, stream, database, root, review)
    require(digest == approved_digest, 'review required')
    hidden = {p.old for p in review.pairs}
    visible = [row for row in result['Items'] if row['Id'] not in hidden]
    return dict(result, Items=visible[start:None if limit is None else start + limit],
                StartIndex=start, TotalRecordCount=len(visible))


def _merge(review, baseline, states):
    root = Path('/srv/range/media/tv')
    require(set(baseline) == {'Version', 'Server', 'Admin', 'Series', 'Episodes'}
            and type(baseline['Version']) is int and baseline['Version'] == 1
            and baseline['Server'] == review.server and UUID(baseline['Admin']).hex == review.admin
            and UUID(baseline['Series']).hex == review.displayed, 'baseline scope')
    merged = deepcopy(baseline)
    entries = merged['Episodes']
    require(type(entries) is list and len(entries) == 173, 'baseline count')
    fields = {'Old', 'New', 'Legacy', 'Replacement', 'Bytes', 'Season', 'Number'}
    for entry in entries:
        require(set(entry) in (fields, fields | {'Alternate'}) and type(entry['Bytes']) is int and entry['Bytes'] > 0
                and all(type(entry[k]) is int and entry[k] >= 0 for k in ('Season', 'Number'))
                and (entry['Season'] != 18 or entry['Number'] not in (4, 5, 6)), 'baseline slot')
        if 'Alternate' in entry:
            alt = entry['Alternate']
            require(set(alt) == {'Tvdb', 'Name', 'Ticks', 'MissingScryerBinding'}
                    and type(alt['MissingScryerBinding']) is bool and alt['Name'].strip()
                    and type(alt['Ticks']) is int and alt['Ticks'] > 0 and re.fullmatch('[1-9][0-9]*', alt['Tvdb'])
                    and all(p.tvdb != alt['Tvdb'] for p in review.pairs), 'baseline alternate')
    for p, state in zip(review.pairs, states, strict=True):
        title = Path(p.legacy).relative_to(root).parts[0]
        require(p.old_ticks == p.new_ticks and root / 'simon' / title in Path(p.replacement).parents, 'display proof')
        entries.append(dict(Old=str(UUID(p.old)), New=str(UUID(p.new)), Legacy=p.legacy, Replacement=p.replacement,
                            Bytes=state[2], Season=18, Number=p.number,
                            DisplayOnly=dict(Tvdb=p.tvdb, Name=p.name, Ticks=p.new_ticks, ScryerBinding='disputed')))
    ids = [UUID(e[k]) for e in entries for k in ('Old', 'New')]
    paths = [e[k] for e in entries for k in ('Legacy', 'Replacement')]
    require(len(set(ids)) == len(set(paths)) == 352 and all(key.int for key in ids)
            and all(root in Path(path).parents and str(Path(path)) == path and '..' not in Path(path).parts
                    for path in paths), 'overlapping or invalid entries')
    merged['Version'] = 2
    return merged


def export_digest(inspected_digest, baseline):
    """Bind approval to the exact private v1 input as well as inspect's reviewed evidence."""
    return hashlib.sha256(json.dumps(['display-v2', inspected_digest, baseline], sort_keys=True).encode()).hexdigest()


def export(get, stream, database, review, baseline, approved_digest):
    """Return data only. No v1 downgrade, installation, or custody authority."""
    snapshot = deepcopy(baseline)
    digest, _, states, history = _inspect(get, stream, database, Path('/srv/range/media/tv'), review)
    require(not any(history) and export_digest(digest, snapshot) == approved_digest, 'history or approval')
    return _merge(review, snapshot, states)
