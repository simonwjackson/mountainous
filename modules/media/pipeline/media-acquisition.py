"""Bounded exact-scope searches. Only Scryer evaluates and queues releases."""

from collections import Counter
from datetime import datetime, timezone
import json
import math
import os
import time
import uuid

INDEXERS = ('NZBGeek', 'altHUB', 'NinjaCentral')
HOUR = 3600

# Prowlarr History (alias h). Only a live search proves provider contact.
UNCACHED_SEARCH = '''h.EventType=2 AND h.Successful=1 AND
    CASE WHEN json_valid(h.Data) THEN CAST(json_extract(h.Data,'$.cached') AS TEXT)='0' END'''


REJECTIONS = {'quality_blocked', 'episode_mismatch', 'title_mismatch', 'db_blocklisted'}


class EvidenceError(ValueError):
    """Only fixed diagnostic codes, never upstream exception text."""


def release_key(candidate):
    size = candidate['sizeBytes']
    if type(size) is not int or size <= 0:
        raise EvidenceError('identity-mismatch')
    if not candidate.get('indexerId'):
        raise EvidenceError('missing-indexer-id')
    return candidate['indexerId'], candidate['source'], candidate['title'], size


def decision(candidates, receipts, session):
    # GraphQL can truncate, merge or reuse results. Only accept a bijection
    # with the candidate sources persisted for these precise runs.
    expected = set()
    ids = set()
    providers = set()
    runs = set()
    for name, receipt in receipts.items():
        provider = receipt.get('indexerId')
        if not provider:
            raise EvidenceError('missing-indexer-id')
        if provider in providers or not receipt['runs']:
            raise EvidenceError('identity-mismatch')
        providers.add(provider)
        total = 0
        for run in receipt['runs']:
            if (type(run['count']) is not int or run['count'] != len(run['sources'])
                    or run.get('persisted', run['count']) != run['count']):
                raise EvidenceError('count-mismatch')
            if run['session'] != session or not run['id'] or run['id'] in runs:
                raise EvidenceError('identity-mismatch')
            runs.add(run['id'])
            total += run['count']
            for source in run['sources']:
                key = release_key(source)
                if (source['session'] != session or source['indexerId'] != provider
                        or source['source'] not in (name, name + ' (newznab)')
                        or not source['candidateId'] or source['candidateId'] in ids
                        or key in expected):
                    raise EvidenceError('identity-mismatch')
                ids.add(source['candidateId'])
                expected.add(key)
        if total != receipt['results']:
            raise EvidenceError('count-mismatch')
    if (not isinstance(candidates, list) or len(candidates) != len(expected)
            or {release_key(c) for c in candidates} != expected):
        raise EvidenceError('identity-mismatch')
    codes = set()
    for candidate in candidates:
        code = candidate.get('autoDecisionCode')
        if (code not in REJECTIONS | {'eligible', 'ambiguous_identity'}
                or candidate.get('autoEligible') is not (code == 'eligible')
                or not all(isinstance(candidate.get(k), str) and candidate[k].strip()
                           for k in ('source', 'title'))):
            raise EvidenceError('invalid-decision')
        codes.add(code)
    return sorted(codes) or ['no_results'], 'eligible' in codes


def proof_complete(proof, now):
    try:
        receipts = proof.get('indexers', {})
        codes, eligible = decision(proof.get('candidates'), receipts, proof.get('session'))
        return (not proof.get('error') and proof.get('eligible') is eligible
                and proof.get('decisions') == codes and bool(proof.get('session'))
                and set(receipts) == set(INDEXERS)
                and all(r.get('complete') is True and r.get('historyId')
                        and 0 <= now - r['contact'] < 24 * HOUR for r in receipts.values()))
    except (AttributeError, KeyError, ValueError, TypeError):
        return False


def report_state(proof, now):
    if not proof_complete(proof, now):
        return 'unknown'
    if proof.get('hold') or proof.get('submission') == 'verify':
        return 'held'
    if proof['eligible']:
        return 'eligible'
    if set(proof['decisions']) <= REJECTIONS | {'no_results'}:
        return 'unavailable'
    return 'unknown'


def unknown_reason(proof):
    # Only observed gaps, not guesses about filtering, dedup or retention.
    if not proof:
        return 'not-searched'
    receipts = proof.get('indexers') or {}
    candidates = proof.get('candidates') or []
    if (isinstance(receipts, dict) and isinstance(candidates, list)
            and any(isinstance(item, dict) and not item.get('indexerId')
                    for item in (*receipts.values(), *candidates))):
        return 'missing-indexer-id'
    if proof.get('error') == 'count-mismatch':
        counts = proof.get('candidateCounts')
        if not isinstance(counts, dict):
            return 'counts-unmeasured'
        if counts.get('api') != counts.get('declared'):
            if counts.get('api') == 200:
                return 'api-at-limit'
            return 'api-count-gap'
        return 'run-link-gap'
    return 'other'


def unavailable(proof, now):
    return report_state(proof, now) == 'unavailable'


def save(path, value):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(value, sort_keys=True))
    tmp.replace(path)


def record_attempt(root, row, phase, entry):
    identity = {k: row[k] for k in ('id', 'libraryId', 'titleId', 'episodeId')}
    with (root / 'acquisition.jsonl').open('a') as journal:
        journal.write(json.dumps(dict(scope=identity, phase=phase, **entry)) + '\n')
        journal.flush()
        os.fsync(journal.fileno())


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
        raise EvidenceError('identity-mismatch')
    return (dict(titleId=title, season=season, episode=number),
            f'{title}:series:episode:{season}:{number}:', external, name)


def matches(data, target, external, name):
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
    # Request the full one-shot window (default 50); never page by searching again.
    candidates = api.graphql('''query($i:SearchReleasesInput!){searchReleases(input:$i){
        indexerId source title sizeBytes autoDecisionCode autoEligible}}''', {'i': dict(target, limit=200)})['searchReleases']
    runs = query('scryer', '''SELECT i.name,r.result_count,r.completion_state,r.search_session_id,
          unixepoch(r.retry_at),r.id,CAST(i.id AS TEXT),
          (SELECT count(*) FROM indexer_search_run_candidate_sources m WHERE m.run_id=r.id)
        FROM indexer_search_runs r LEFT JOIN indexers i ON i.id=r.indexer_id
        WHERE unixepoch(r.created_at)>=? AND substr(r.scope_key,1,length(?))=?''',
        (entry['attempt'], prefix, prefix))
    # Even unassignable runs may carry a provider-wide quota deadline.
    retry = max((run[4] or 0 for run in runs), default=0)
    if retry:
        entry['providerRetryAt'] = retry
        entry['retryAt'] = max(entry['retryAt'], retry)
    sessions = {run[3] for run in runs}
    if not sessions or not all(sessions):
        raise EvidenceError('missing-session')
    if len(sessions) != 1:
        raise EvidenceError('competing-sessions')
    receipts = {}
    persisted_total = 0
    for indexer, count, state, session, _, run_id, provider, persisted in runs:
        receipt = receipts.setdefault(indexer, dict(results=0, complete=True, states=[],
                                                     indexerId=provider, runs=[]))
        if not indexer or receipt['indexerId'] != provider:
            raise EvidenceError('identity-mismatch')
        receipt['runs'].append(dict(id=run_id, session=session, count=count, persisted=persisted))
        persisted_total += persisted
        receipt['results'] += count
        receipt['complete'] &= state == 'complete'
        receipt['states'].append(state)
    for indexer, event, stamp, raw in query('prowlarr', f'''SELECT i.Name,h.Id,unixepoch(h.Date),
        json_object('query',json_extract(Data,'$.query'),
            'queryType',json_extract(Data,'$.queryType'),'season',json_extract(Data,'$.season'),
            'episode',json_extract(Data,'$.episode'),'tvdbId',json_extract(Data,'$.tvdbId'),
            'imdbId',json_extract(Data,'$.imdbId'),'tmdbId',json_extract(Data,'$.tmdbId'))
        FROM History h JOIN Indexers i ON i.Id=h.IndexerId WHERE h.Id>? AND {UNCACHED_SEARCH}
        AND unixepoch(h.Date)>=? ORDER BY h.Id''', (last, entry['attempt'])):
        if indexer in receipts and matches(json.loads(raw), target, external, name):
            receipts[indexer].update(contact=stamp, historyId=event)
    entry.update(searched=entry['attempt'], session=sessions.pop(), indexers=receipts,
                 candidates=candidates)
    # 0.21.15 counts raw strategy hits, returns ranked decisions and retains
    # links only for reusable fingerprints. Count links even on early exit;
    # absent sources means not read, not an observed empty corpus.
    declared = sum(r['results'] for r in receipts.values())
    entry['candidateCounts'] = dict(declared=declared, api=len(candidates),
                                    persisted=persisted_total)
    if len(candidates) != declared:
        raise EvidenceError('count-mismatch')
    for receipt in receipts.values():
        for run in receipt['runs']:
            links = query('scryer', '''SELECT m.search_session_id,CAST(s.indexer_id AS TEXT),
                s.source,c.id,c.title,c.size_bytes FROM indexer_search_run_candidate_sources m
                LEFT JOIN indexer_search_candidate_sources s ON s.id=m.source_id
                LEFT JOIN indexer_search_candidates c ON c.id=s.candidate_id
                WHERE m.run_id=? LIMIT ?''', (run['id'], run['count'] + 1))
            run['sources'] = [dict(session=session, indexerId=provider, source=source,
                                   candidateId=cid, title=title, sizeBytes=size)
                              for session, provider, source, cid, title, size in links]
    entry['decisions'], entry['eligible'] = decision(candidates, receipts, entry['session'])


def deadline(value):
    # Prowlarr also stores UTC without an offset. Never round a retry down.
    stamp = datetime.fromisoformat(value)
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=timezone.utc)
    return math.ceil(stamp.timestamp())


def provider_deadline(query):
    rows = query('scryer', '''SELECT i.name,i.is_enabled,i.enable_auto_search,
        i.disabled_until,b.indexer_id,b.disabled_until FROM indexers i
        LEFT JOIN indexer_system_backoffs b ON b.indexer_id=i.id LIMIT 65''')
    names = []
    deadlines = []
    for name, enabled, auto, configured, backoff, system in rows:
        if enabled not in (0, 1) or auto not in (0, 1):
            raise EvidenceError('invalid-indexer-settings')
        if not enabled or not auto:
            continue
        if not isinstance(name, str) or not name.strip() or name in names:
            raise EvidenceError('invalid-indexer-name')
        names.append(name)
        if configured is not None:
            deadlines.append(deadline(configured))
        if backoff is not None:
            deadlines.append(deadline(system))
    if not names or len(rows) > 64:
        raise EvidenceError('invalid-auto-indexers')
    # IDs are local to each service. Match the same names as the contact receipts.
    statuses = query('prowlarr', '''SELECT i.Name,s.DisabledTill FROM Indexers i
        LEFT JOIN IndexerStatus s ON s.ProviderId=i.Id
        WHERE i.Name IN (SELECT value FROM json_each(?)) LIMIT 65''', (json.dumps(names),))
    if sorted(name for name, _ in statuses) != sorted(names):
        raise EvidenceError('provider-mismatch')
    deadlines.extend(deadline(value) for _, value in statuses if value is not None)
    return max(deadlines, default=0)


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
    # The one-shot title query fans out to every indexer. Do not spend a
    # second request on a cooling provider by switching titles or restarting.
    resume = max((e.get('providerRetryAt', 0) for e in evidence.values()), default=0)
    snapshot = root / 'indexer-backoff.json'
    for row in sorted(rows, key=priority):
        if clock() < resume:
            break
        if count >= 5 or time.monotonic() - start >= 55:
            break
        stamp = clock()
        old = evidence.get(row['id'], {})
        if old.get('submission') == 'verify' or stamp < old.get('retryAt', 0):
            continue
        # A lost GraphQL reply can still change either service's cooldown.
        # Recheck before each attempt, independent of contact/health alerts.
        try:
            resume = max(resume, provider_deadline(query))
        except Exception:
            bad['indexer-backoff'] = 'Provider cooldown unknown. Check Scryer and Prowlarr status reads.'
            save(snapshot, dict(at=clock(), error='cooldown-unknown'))
            break
        stamp = clock()
        if stamp < resume:
            break
        snapshot.unlink(missing_ok=True)
        if time.monotonic() - start >= 55:
            break
        count += 1
        if old and 'attemptId' not in old:
            record_attempt(root, row, 'legacy', old)
        evidence[row['id']] = entry = dict(attemptId=uuid.uuid4().hex, attempt=stamp,
                                            retryAt=stamp + HOUR)
        record_attempt(root, row, 'started', entry)
        save(path, evidence)
        try:
            search(api, query, row, entry)
            entry['hold'] = hold_reason(root, query, row)
            if proof_complete(entry, clock()):
                entry["retryAt"] = max(entry["retryAt"], stamp + 18 * HOUR)
        except EvidenceError as error:
            entry['error'] = error.args[0]
        except Exception:
            entry['error'] = 'search-failed'
        record_attempt(root, row, 'finished', entry)
        save(path, evidence)
        resume = max(resume, entry.get('providerRetryAt', 0))
    if clock() < resume:
        save(snapshot, dict(at=clock(), retryAt=resume))
        bad['indexer-backoff'] = f'Provider retry at epoch {resume}. Check quota in Prowlarr.'
    observed = clock()
    states = [report_state(evidence.get(r['id'], {}), observed) for r in rows]
    incomplete = states.count('unknown')
    if incomplete:
        reasons = Counter(unknown_reason(evidence.get(row['id']))
                          for row, state in zip(rows, states) if state == 'unknown')
        summary = ', '.join(f'{key}: {value}' for key, value in sorted(reasons.items()))
        bad['partial-search'] = (f'{incomplete} items have unknown eligibility ({summary}). '
                                 'Inspect evidence.json.')
    conflicts = [r for r in rows if evidence.get(r['id'], {}).get('hold') in (
        'scope-conflict', 'completed-unmapped', 'multiple-owners', 'invalid-deletion-holds')]
    if conflicts:
        bad['scope-hold'] = f'{len(conflicts)} identity holds. Verify ownership and file maps in evidence.json.'
    # queueBestRelease would make another search, not submit this decision.
    notices = []
    if any(entry.get('submission') == 'verify' for entry in evidence.values()):
        notices.append('Lost queue response. Reconcile evidence.json against Scryer before retrying.')
    if 'eligible' in states:
        notices.append('Eligible search results. Verify native Scryer submissions; pipeline is read-only.')
    if notices:
        bad['submission'] = ' '.join(notices)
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
