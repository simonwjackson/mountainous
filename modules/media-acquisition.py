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
            entry['providerRetryAt'] = max(entry.get('providerRetryAt', 0), retry)
            entry['retryAt'] = max(entry.get('retryAt', 0), retry)
    for indexer, event, stamp, raw in query('prowlarr', '''SELECT i.Name,h.Id,unixepoch(h.Date),
        json_object('cached',json_extract(Data,'$.cached'),'query',json_extract(Data,'$.query'),
            'queryType',json_extract(Data,'$.queryType'),'season',json_extract(Data,'$.season'),
            'episode',json_extract(Data,'$.episode'),'tvdbId',json_extract(Data,'$.tvdbId'),
            'imdbId',json_extract(Data,'$.imdbId'),'tmdbId',json_extract(Data,'$.tmdbId'))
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
    submitted = False
    # The one-shot title query fans out to every indexer. Do not spend a
    # second request on a cooling provider by switching titles or restarting.
    resume = max((e.get('providerRetryAt', 0) for e in evidence.values()), default=0)
    for row in sorted(rows, key=priority):
        if clock() < resume:
            break
        if count >= 5 or time.monotonic() - start >= 55:
            break
        stamp = clock()
        old = evidence.get(row['id'], {})
        if stamp < old.get('retryAt', 0):
            continue
        count += 1
        evidence[row['id']] = entry = dict(attempt=stamp, retryAt=stamp + HOUR)
        if old.get('submission'):
            entry['submission'] = old['submission']
        save(path, evidence)
        try:
            search(api, query, row, entry)
            entry['hold'] = hold_reason(root, query, row)
            if proof_complete(entry, clock()):
                if not entry['eligible'] or entry['hold']:
                    entry['retryAt'] = max(entry['retryAt'], stamp + 18 * HOUR)
                elif (allow_download and not submitted and entry.get('submission') != 'verify'
                      and isolation_and_capacity() and not hold_reason(root, query, row)):
                    submitted = True
                    entry['submission'] = 'verify'
                    save(path, evidence)
                    scope_input = ({'episode': row['episodeId']} if row['episodeId'] else {'title': True})
                    entry['submission'] = api.mutate('queueBestRelease', 'QueueBestReleaseInput', {
                        'titleId': row['titleId'], 'scope': scope_input,
                        'replaceInProgress': False}, 'status jobId sourceTitle')
        except Exception as error:
            entry['error'] = type(error).__name__
        save(path, evidence)
        resume = max(resume, entry.get('providerRetryAt', 0))
    if clock() < resume:
        bad['indexer-backoff'] = f'Provider retry at epoch {resume}. Check quota in Prowlarr.'
    incomplete = sum(not proof_complete(evidence.get(r['id'], {}), clock())
                     for r in rows)
    if incomplete:
        bad['partial-search'] = f'{incomplete} items lack fresh per-indexer contacts. Inspect evidence.json.'
    conflicts = [r for r in rows if evidence.get(r['id'], {}).get('hold') in (
        'scope-conflict', 'completed-unmapped', 'multiple-owners', 'invalid-deletion-holds')]
    if conflicts:
        bad['scope-hold'] = f'{len(conflicts)} identity holds. Verify ownership and file maps in evidence.json.'
    if any(evidence.get(r['id'], {}).get('submission') == 'verify' for r in rows):
        bad['submission'] = 'Lost queue response. Reconcile evidence.json against Scryer before retrying.'
    return evidence


def deletion_hold(root, row):
    try:
        holds = json.loads((root / 'deletion-holds.json').read_text())
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        return 'invalid-deletion-holds'
    if not isinstance(holds, list):
        return 'invalid-deletion-holds'
    for hold in holds:
        if (not isinstance(hold, dict) or 'episodeId' not in hold
                or not all(isinstance(hold.get(k), str) and hold[k].strip()
                           for k in ('eventId', 'libraryId', 'titleId'))
                or (hold['episodeId'] is not None and not (
                    isinstance(hold['episodeId'], str) and hold['episodeId'].strip()))):
            return 'invalid-deletion-holds'
        if (hold['libraryId'] == row['libraryId'] and hold['titleId'] == row['titleId']
                and hold['episodeId'] in (None, row['episodeId'])):
            return 'intentional-deletion'
    return None


def hold_reason(root, query, row):
    deletion = deletion_hold(root, row)
    if deletion:
        return deletion
    facts = query('scryer', '''SELECT w.status, t.monitored,
        CASE WHEN t.facet='movie' THEN date(t.digital_release_date)<=date('now')
             ELSE e.monitored AND date(e.air_date)<=date('now') END,
        EXISTS (SELECT 1 FROM file_episode_map m LEFT JOIN media_files f ON f.id=m.file_id
                WHERE m.episode_id=e.id AND (f.title_id IS NOT t.id
                    OR m.role IS NOT 'primary' OR f.role IS NOT 'primary')),
        EXISTS (SELECT 1 FROM media_files f LEFT JOIN file_episode_map m ON m.file_id=f.id
                WHERE f.title_id=t.id AND f.role='primary'
                  AND (t.facet='movie' OR (m.episode_id=e.id AND m.role='primary'))),
        EXISTS (SELECT 1 FROM title_external_ids x JOIN title_external_ids y
                ON x.source=y.source AND x.external_id=y.external_id
                JOIN titles other ON other.id=y.title_id AND other.facet=t.facet
                WHERE x.title_id=t.id AND x.source IN ('tvdb','imdb','tmdb')
                AND other.id<>t.id AND other.deleted_at IS NULL),
        EXISTS (SELECT 1 FROM pending_releases WHERE wanted_item_id=w.id
                AND status IN ('waiting','needs_review','processing','standby')),
        EXISTS (SELECT 1 FROM download_submissions WHERE title_id=t.id
                AND (episode_id=e.id OR episode_id IS NULL)
                AND (tracked_state IS NULL OR tracked_state NOT IN ('failed','imported')
                     OR unixepoch(submitted_at)>unixepoch()-86400))
        FROM wanted_items w JOIN titles t ON t.id=w.title_id
        LEFT JOIN episodes e ON w.episode_id=e.id AND e.title_id=t.id
        WHERE w.id=? AND t.library_id=? AND t.id=? AND w.episode_id IS ?
          AND t.deleted_at IS NULL AND ((t.facet='movie' AND w.episode_id IS NULL)
            OR (t.facet='series' AND e.id IS NOT NULL AND NOT EXISTS (
              SELECT 1 FROM episodes other WHERE other.title_id=t.id AND other.id<>e.id
              AND other.season_number=e.season_number AND other.episode_number=e.episode_number)))''',
        (row['id'], row['libraryId'], row['titleId'], row['episodeId']))
    if len(facts) != 1:
        return 'scope-conflict'
    status, monitored, released, conflict, mapped, ambiguous, pending, download = facts[0]
    if conflict:
        return 'scope-conflict'
    if mapped:
        return 'already-mapped'
    if status == 'completed' or row['status'] == 'COMPLETED':
        return 'completed-unmapped'
    if ambiguous:
        return 'multiple-owners'
    if status != 'wanted' or row['status'] != 'WANTED' or not monitored or not released:
        return 'not-monitored-wanted-or-released'
    if pending or download:
        return 'check-pending-or-download'
    return None
