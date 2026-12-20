"""Bounded exact-scope searches. Only Scryer evaluates and queues releases."""

import json
import time

INDEXERS = ('NZBGeek', 'altHUB', 'NinjaCentral')
HOUR = 3600


def proof_complete(proof, now):
    receipts = proof.get('indexers', {})
    return (bool(proof.get('session')) and set(receipts) == set(INDEXERS)
            and all(r.get('complete') is True and r.get('historyId')
                    and 0 <= now - r['contact'] < 24 * HOUR for r in receipts.values()))


def unavailable(proof, now):
    return (proof_complete(proof, now) and proof.get('eligible') is False
            and not proof.get('error') and not proof.get('hold')
            and bool(proof.get('decisions')) and set(proof['decisions']) <= {
                'quality_blocked', 'episode_mismatch', 'title_mismatch', 'db_blocklisted',
                'no_results'})


def save(path, value):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(value, sort_keys=True))
    tmp.replace(path)


def scope(query, row):
    title, episode = row['titleId'], row['episodeId']
    [(facet, name)] = query('scryer', '''SELECT facet,name FROM titles
        WHERE id=? AND library_id=? AND deleted_at IS NULL''', (title, row['libraryId']))
    external = dict(query('scryer', '''SELECT source,external_id FROM title_external_ids
        WHERE title_id=?''', (title,)))
    if facet == 'movie' and not episode and row['seasonNumber'] is None:
        return {'titleId': title}, title + ':movie:title:-:-:-', external, name
    [(season, number)] = query('scryer', '''SELECT season_number,episode_number FROM episodes
        WHERE id=? AND title_id=?''', (episode, title))
    if not season or not number or facet != 'series' or season != row['seasonNumber']:
        raise ValueError('unresolved scope')
    return (dict(titleId=title, season=season, episode=number),
            f'{title}:series:episode:{season}:{number}:', external, name)


def matches(data, target, external, name):
    if str(data.get('cached')) != '0':
        return False
    if 'episode' in target:
        if (data.get('queryType') != 'tvsearch' or data.get('season') != target['season']
                or data.get('episode') != target['episode']):
            return False
    elif data.get('queryType') != 'movie':
        return False
    ids = {k: str(data[k+'Id']) for k in ('tvdb', 'imdb', 'tmdb') if data.get(k+'Id')}
    if ids:
        return all(external.get(k) == value for k, value in ids.items())
    return bool(name and data.get('query') == name)


def search(api, query, row, entry):
    target, prefix, external, name = scope(query, row)
    [(last,)] = query('prowlarr', 'SELECT coalesce(max(Id),0) FROM History')
    candidates = api.graphql('''query($i:SearchReleasesInput!){searchReleases(input:$i){
        source title autoDecisionCode autoEligible}}''', {'i': target})['searchReleases']
    runs = query('scryer', '''SELECT i.name,r.result_count,r.completion_state,r.search_session_id,
          unixepoch(r.retry_at) FROM indexer_search_runs r JOIN indexers i ON i.id=r.indexer_id
        WHERE unixepoch(r.created_at)>=? AND substr(r.scope_key,1,length(?))=?''',
        (entry['attempt'], prefix, prefix))
    sessions = {run[3] for run in runs}
    if len(sessions) != 1 or not all(sessions):
        raise ValueError('missing or competing search sessions')
    receipts = {}
    for indexer, count, state, _, retry in runs:
        receipt = receipts.setdefault(indexer, dict(results=0, complete=True, states=[]))
        receipt['results'] += count
        receipt['complete'] &= state == 'complete'
        receipt['states'].append(state)
        if retry:
            entry['retryAt'] = max(entry.get('retryAt', 0), retry)
    for indexer, event, stamp, raw in query('prowlarr', '''SELECT i.Name,h.Id,unixepoch(h.Date),h.Data
        FROM History h JOIN Indexers i ON i.Id=h.IndexerId WHERE h.Id>? AND h.EventType=2
        AND h.Successful=1 AND unixepoch(h.Date)>=? ORDER BY h.Id''', (last, entry['attempt'])):
        if indexer in receipts and matches(json.loads(raw), target, external, name):
            receipts[indexer].update(contact=stamp, historyId=event)
    codes = sorted({c['autoDecisionCode'] or 'unknown' for c in candidates})
    entry.update(searched=entry['attempt'], session=sessions.pop(), indexers=receipts,
                 decisions=codes or ['no_results'], candidates=candidates,
                 eligible=any(c['autoEligible'] is True and c['autoDecisionCode'] == 'eligible'
                              for c in candidates))


def run(api, rows, bad, now, allow_download, root, query, isolation_and_capacity):
    path = root / 'evidence.json'
    evidence = json.loads(path.read_text()) if path.exists() else {}
    start = time.monotonic()
    def clock():
        return now + int(time.monotonic() - start)

    def priority(row):
        old = evidence.get(row['id'], {})
        return (old.get('attempt', 0), row.get('lastSearchAt') or '', row['id'])

    count = 0
    for row in sorted(rows, key=priority):
        if count >= 5 or time.monotonic() - start >= 55:
            break
        stamp = clock()
        old = evidence.get(row['id'], {})
        if stamp < old.get('retryAt', 0):
            continue
        count += 1
        evidence[row['id']] = entry = dict(attempt=stamp, retryAt=stamp + HOUR)
        save(path, evidence)
        try:
            search(api, query, row, entry)
            if proof_complete(entry, clock()):
                entry['retryAt'] = max(entry['retryAt'], stamp + 18 * HOUR)
        except Exception as error:
            entry['error'] = type(error).__name__
        save(path, evidence)
    incomplete = sum(not proof_complete(evidence.get(r['id'], {}), clock())
                     for r in rows)
    if incomplete:
        bad['partial-search'] = f'{incomplete} items lack fresh per-indexer contacts. Inspect evidence.json.'
    return evidence
