#!/usr/bin/env -S nix --offline shell nixpkgs#python3 --command python3 -B
"""Run with the pinned crates/scryer/src/db directory as argument."""
from importlib.util import module_from_spec, spec_from_file_location
import sqlite3
import sys
from pathlib import Path
from unittest.mock import Mock, patch

# The disposable probe receives a flat copy of the same production modules.
source = Path(__file__).resolve().parent
modules = source.parents[1] / 'pipeline' if source.name == '_tests' else source.parent / 'modules'
sys.path[:0] = [str(modules), str(modules.parent / 'reliability/media-reliability')]
spec = spec_from_file_location('media_acquisition', modules / 'media-acquisition.py')
a = sys.modules['media_acquisition'] = module_from_spec(spec)
spec.loader.exec_module(a)
import media_pipeline as p
import media_movie_holds as h
import refresh

source = Path(sys.argv[1])
schema = sqlite3.connect(':memory:')
schema.execute('pragma temp_store=memory')
files = sorted((source / 'migrations').glob('*.sql'))
tail = [f for f in files if int(f.name[:4]) > 341]
assert [int(f.name[:4]) for f in tail] == list(range(342, 377))
for file in [source / 'baselines/0341_baseline.sql', *tail]:
    try:
        schema.executescript(file.read_text())
    except sqlite3.Error:
        print(file.name)
        raise
print('SQLite', sqlite3.sqlite_version, '0341 +', len(tail), 'through', tail[-1].name)
schema.execute('pragma query_only=on')
seen = set()


def explain(sql, args):
    schema.execute('EXPLAIN ' + sql, args).fetchall()
    result = schema.execute(sql, args).fetchall()
    expected = []
    if sql.startswith('SELECT count(*),min('):
        expected = [(0, None)]
    elif 'CROSS JOIN json_each' in sql:
        expected = [('w', 'i', None, None)]
    elif 'NOT :released AND (EXISTS' in sql:
        expected = [(0,)]
    elif sql == "select id,facet from libraries":
        expected = sorted((f + "_default_library", f) for f in refresh.KEYS)
        result.sort()
    assert result == expected, (sql, result)
    if sql not in seen:
        seen.add(sql)
        print(len(seen), result, ' '.join(sql.split()))


class Rows:
    def __init__(self, *answers):
        self.answers = iter(answers)

    def __call__(self, db, sql, args=()):
        if db == 'scryer':
            explain(sql, args)
        else:
            assert db == 'prowlarr'
        return next(self.answers)

    def execute(self, sql, args=()):
        rows = self('scryer', sql, args)
        cursor = Mock()
        cursor.__iter__ = Mock(return_value=iter(rows))
        cursor.fetchall.return_value = rows
        cursor.fetchone.return_value = rows[0] if rows else None
        return cursor


api = Mock()
api.graphql.return_value = dict(acquisitionSettings=dict(enabled=True),
                                pendingImportCounts=dict(movie=0, series=0, anime=0))
zero = [(0, None)]
with patch.object(p, 'query', Rows([], [], zero, [], zero, zero, zero, [], [])), \
     patch.object(p, 'missing', return_value=[]), patch.object(p, 'read', return_value={}), \
     patch.object(p, 'retained_payloads', return_value=(0, 0, 0, None)), \
     patch.object(p, 'LEGACY_STAGING', Mock(iterdir=lambda: [])):
    p.backlog(api, {}, 0)
    p.primary_files()
    p.check_staging({})
    p.operations(api, {})
    p.active_search()
row = dict(id='w', titleId='t', libraryId='l', episodeId='e', seasonNumber=1,
           lastSearchAt=None, status='WANTED')
p.native_coverage(Rows([('i', 1, 1, None, None)], [('l', 'TV', 'series', None, None)],
                       [(0, 't', 'l', 'series', 1, 'e', 1, 1, 0, 'c', 'w', 'wanted', 't',
                         'e', 'episode', 'c', None, None, None)], [('w', 'i', None, None)]), [row], 0)
api.graphql.return_value = dict(searchReleases=[])
a.search(api, Rows([('series', 'TV')], [], [(1, 1)], [(0,)],
                   [('provider', 0, 'complete', 'session', None, 'run', 'i', 0)], [], []),
         row, dict(attempt=0))
a.provider_deadline(Rows([('provider', 1, 1, None, None, None)], [('provider', None)]))
with patch.object(a, 'deletion_hold', return_value=None):
    a.hold_reason(None, Rows([]), row)

hold = dict(titleId='t', wantedId='w', submissionId='s', importEventId='event', libraryId='l',
            createdAt='1', submittedAt='2', occurredAt='3')
h.verify_workflows(Rows([]), hold)
h.verify_imports(Rows([]), [hold], {})
imp = ('processing', 'series_download', 'client', 'type', 'download', None)
h.import_orphan(Rows([('s', 'other', 'client', 'type', 'download')], [(1,)]), {'t'}, (*imp, '{}'))
payload = '{"release_evidence":{"ScryerSubmission":{"title_id":"other","facet":"series","scope":{"Episode":{"episode_id":"e"}}}}}'
h.import_orphan(Rows([], [], []), {'t'}, (*imp, payload))
h.verify(Rows([('w', 't', '1', 'paused', 'movie', None, None, None, None)],
              [('s', 't', '2', 'imported', 'movie', None, None, None)], [('completed', 's')],
              [('event', 't', '3', 'movie')], [('l', 1)], [(0,)]), hold)
h.native_update(Rows([('4',)]), hold)
refresh.observe(sqlite3.connect(':memory:'), Rows([(f, f) for f in refresh.KEYS], [], [], []),
                [dict(key=k, schedule=dict(nextRunAt='2030-01-01T00:00:00Z'))
                 for k in refresh.KEYS.values()], 0)
assert len(seen) == 35, len(seen)
