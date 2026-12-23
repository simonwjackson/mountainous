"""Library routing regression for the isolated media-scryer-background fixture."""
import importlib.util
from pathlib import Path
import time

spec = importlib.util.spec_from_file_location('common', Path(__file__).resolve().parents[4] / 'scripts/media-scryer-common.py')
common = importlib.util.module_from_spec(spec)
spec.loader.exec_module(common)


def entries(providers):
    return [dict(indexerId=p.indexer, enabled=True, priority=1, categories=[]) for p in providers]


def routing(query, mutate, library, servers, db, seed, cursor, requests, receipts, states, wait):
    def override():
        return query('query($id:ID!){librarySettings(libraryId:$id){indexerRoutingOverride{indexerId enabled}}}',
                     dict(id=library))['librarySettings']['indexerRoutingOverride']

    def facet():
        return query('{indexerRouting(scope:SERIES){indexerId enabled}}')['indexerRouting']

    def inherited(n):
        assert override() is None and facet() == default
        with db:
            seed([n])
        query(f'mutation{{resumeWantedItem(id:"w{n}"){{id}}}}')
        wait(lambda: cursor() and cursor()[0] == f'"episode:e{n}"', 15)
        time.sleep(3)  # the cursor is stored before the walk
        assert states()[f'w{n}'] == ('wanted', None) and not any(requests())
        assert not any(key == f'episode:e{n}' for key, _ in receipts())
        print('Inherited', cursor(), requests(), states())

    # Establish the disposable fixture's initial facet once, before any targets exist.
    mutate('updateIndexerRouting', 'UpdateIndexerRoutingInput',
           dict(scope='SERIES', entries=entries(servers[3:])), 'indexerId enabled')
    default = [dict(indexerId=servers[3].indexer, enabled=True)]
    name = 'Simon Series'
    seven = dict(useSeasonFolders=False, qualityProfileId='4k', requestQualityProfileIds=['1080p', '4k'],
                 nfoWriteOnImport=False, importMode='HARDLINK_OR_COPY', setPermissionsLinux=True, folderChmod='775')
    mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=library, name=name, settings=seven), 'id')

    def stored():
        return dict(db.execute('''SELECT d.key_name,v.value_json FROM settings_values v
            JOIN settings_definitions d ON d.id=v.setting_definition_id WHERE v.scope_id=?''', (library,)))

    initial = stored()
    assert set(initial) == {'rename.use_season_folders', 'quality.profile_id', 'quality.request_profile_ids',
                            'nfo.write_on_import.series', 'import.mode', 'permissions.set_linux', 'permissions.folder_chmod'}, initial
    inherited(1)
    assert not receipts() and not db.execute('SELECT 1 FROM indexer_search_runs LIMIT 1').fetchone()

    receipt = common.add_indexers(query, name, entries(servers[:3]))
    assert common.library_overrides(receipt['before']['library']['settings']) == seven
    applied = stored()
    assert set(applied) == set(initial) | {'indexer.routing'} and applied.items() >= initial.items()
    automatic = {p.indexer for p in servers[:3]}
    assert {p['indexerId'] for p in override() if p['enabled']} == automatic | {servers[3].indexer} and facet() == default
    query('mutation{resumeWantedItem(id:"w1"){id}}')
    wait(lambda: states()['w1'][1] is not None, 30)
    assert {provider for key, provider in receipts() if key == 'episode:e1'} == automatic
    assert requests() == [['1'], ['1'], ['1'], []]
    print('Override', requests(), states())
    for server in servers:
        server.searches.clear()
    common.rollback_indexers(query, receipt)
    assert stored() == initial
    print('Restored', initial)
    # A full wrap would leave the cursor at e1. Retire it to witness the next walk.
    query('mutation{pauseWantedItem(id:"w1"){id}}')
    inherited(2)
    other_libraries(query, mutate, entries(servers[:3]), entries(servers[3:]), seven)


def other_libraries(query, mutate, automatic, interactive, seven):
    # updateIndexerRouting has no libraryId. updateLibrary is the replacement API.
    schema = query('''{routing:__type(name:"UpdateIndexerRoutingInput"){inputFields{name}}
        mutation:__type(name:"MutationRoot"){fields(includeDeprecated:true){name}}}''')
    assert {f['name'] for f in schema['routing']['inputFields']} == {'scope', 'entries'}
    assert {f['name'] for f in schema['mutation']['fields'] if 'Library' in f['name'] and
            f['name'].startswith(('set', 'update'))} == {'updateLibrary', 'updateLibraryPaths', 'setUserLibraryPermissions'}
    [client] = query('{downloadClientConfigs{id}}')['downloadClientConfigs']
    download = [dict(clientId=client['id'], enabled=True, category='fixture', removeCompleted=False, removeFailed=True)]
    libraries = {row['facet']: row['id'] for row in query('{libraries{id facet}}')['libraries']}
    for scope in ('MOVIE', 'ANIME'):
        mutate('updateIndexerRouting', 'UpdateIndexerRoutingInput', dict(scope=scope, entries=interactive), 'indexerId')
    movie = seven.copy()
    del movie['useSeasonFolders']
    for scope, name, settings in [('MOVIE', 'Simon Movies', movie), ('ANIME', 'Anime', dict(downloadClientRouting=download))]:
        mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=libraries[scope], name=name, settings=settings), 'id')
        receipt = common.add_indexers(query, name, automatic)
        assert common.add_indexers(query, name, automatic) is None
        common.rollback_indexers(query, receipt)
        print(name, 'round trip', list(common.library_overrides(receipt['before']['library']['settings'])))

    for scope, name in [('MOVIE', 'Family Movies'), ('SERIES', 'Family Series')]:
        root = Path.home() / name
        root.mkdir()
        mutate('createLibrary', 'CreateLibraryInput', dict(facet=scope, name=name,
               roots=[dict(path=str(root), isDefault=True)], settings=dict(indexerRouting=automatic,
               downloadClientRouting=download)), 'id')
        assert common.add_indexers(query, name, automatic) is None
        print(name, 'already routed')

    # Negative control in a throwaway library: a route-only input is not a patch.
    root = Path.home() / 'control'
    root.mkdir()
    control = mutate('createLibrary', 'CreateLibraryInput', dict(facet='SERIES', name='Control',
                     roots=[dict(path=str(root), isDefault=True)], settings=dict(seven, searchLanguages=['fr'])), 'id')

    def read_control():
        return query('query($id:ID!){librarySettings(libraryId:$id){' + common.SETTINGS_FIELDS + '}}',
                     dict(id=control['id']))['librarySettings']

    original = read_control()
    assert common.library_overrides(original) == seven and original['searchLanguages']
    mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=control['id'], settings=dict(indexerRouting=automatic)), 'id')
    saved = read_control()
    assert set(common.library_overrides(saved)) == {'indexerRouting'}
    assert saved['searchLanguages'] == original['searchLanguages']
    print('Control: route-only replacement lost all seven overrides; kept searchLanguages')


def refresh_series(query, wait):
    # Run the scheduler's job on demand, not a full scan or a timer simulation.
    job = query('mutation{triggerJob(jobKey:BACKGROUND_LIBRARY_REFRESH_SERIES){id}}')['triggerJob']['id']

    def finished():
        for run in query('{recentJobRuns{id status completedAt summaryText}}')['recentJobRuns']:
            if run['id'] == job and run['completedAt']:
                assert run['status'] == 'COMPLETED', run
                print('Refresh', run['summaryText'])
                return True
    wait(finished, 25)


def retained_pack(query, servers, db, requests, states, restart, wait, release):
    # Let Scryer rank, grab and save the runner-up. Either release can win.
    servers[1].offer = release
    servers[2].offer = release + '.COMPLETE'
    assert common.add_indexers(query, 'Simon Series', entries(servers[:3]))
    query('mutation{resumeWantedItem(id:"w1"){id}}')
    wait(lambda: all(status == 'grabbed' for status, _ in states().values()), 30)
    [(saved, name)] = db.execute("""SELECT id,release_title FROM pending_releases
                                  WHERE wanted_item_id='w1' AND status='standby'""")
    [(first, _)] = servers[0].adds
    assert first['nzbname'] != [name]
    for server in servers:
        server.offer = False
        server.searches.clear()

    # Second synthetic starting snapshot: no active submission, E02 completed
    # but lost, siblings reopened. Keep native standby and search coverage intact.
    with db:
        db.execute('DELETE FROM download_submission_episode_links')
        db.execute('DELETE FROM download_submissions')
        db.execute("""UPDATE wanted_items SET status=CASE WHEN id='w2' THEN 'completed' ELSE 'wanted' END,
                      grabbed_release=NULL""")
    assert states()['w2'][0] == 'completed'
    query('mutation{pauseWantedItem(id:"w2"){id}}')
    restart()
    refresh_series(query, wait)
    assert states()['w2'][0] == 'paused'
    assert db.execute('SELECT status FROM pending_releases WHERE id=?', (saved,)).fetchone() == ('standby',)
    assert len(servers[0].adds) == 1
    query('mutation{resumeWantedItem(id:"w1"){id}}')
    wait(lambda: len(servers[0].adds) == 2, 25)
    assert servers[0].adds[1][0]['nzbname'] == [name]
    wait(lambda: states()['w2'][0] == 'grabbed', 10)
    print('UNSAFE: standby submitted across pause', name, requests(), states())
    assert not any(requests())


def protect(strategy, query, mutate, servers, db, requests, states, restart, wait, release, stem):
    def verify():
        assert dict(db.execute('SELECT id,monitored FROM episodes')) == {
            'e1': strategy != 'off', 'e2': True, 'e3': True}
        if strategy == 'off':
            assert not db.execute("SELECT 1 FROM wanted_items WHERE episode_id='e1'").fetchall()
        elif strategy == 'pause':
            assert states()['w1'] == ('paused', None)

    assert not db.execute('SELECT 1 FROM media_files').fetchall()
    assert states()['w1'] == ('completed', None)
    assert not db.execute('SELECT 1 FROM file_episode_map').fetchall()
    if strategy == 'standby':
        return retained_pack(query, servers, db, requests, states, restart, wait, release)
    if strategy == 'pause':
        assert query('mutation{pauseWantedItem(id:"w1"){id}}')['pauseWantedItem']['id'] == 'w1'
    elif strategy == 'off':
        assert mutate('setEpisodeMonitored', 'SetEpisodeMonitoredInput', dict(episodeId='e1', monitored=False),
                      'id monitored') == dict(id='e1', monitored=False)
    verify()
    restart()
    refresh_series(query, wait)
    verify()
    assert not any(requests())
    servers[1].offer = release
    assert common.add_indexers(query, 'Simon Series', entries(servers[:3]))
    query('mutation{resumeWantedItem(id:"w2"){id}}')
    wait(lambda: all(states()[key][1] for key in ('w2', 'w3')), 30)
    verify()
    adds = [params['nzbname'] for server in servers for params, _ in server.adds]
    print(strategy, release, requests(), states(), adds)
    # Complete.Series never dispatched even in the control: no safety inference.
    title_pack = release.endswith(('.S01-S02', '.Complete.Series'))
    single = release.endswith('.S01E01')
    submitted = (strategy == 'control' and not release.endswith('.Complete.Series')) or (
        strategy == 'off' and not single)
    assert adds == ([[stem]] if submitted else [])
    if strategy == 'control':
        assert states()['w1'][0] == ('grabbed' if submitted else 'completed')
    for key in ('w2', 'w3'):
        assert states()[key][0] == ('grabbed' if submitted and not single else 'wanted')
    if title_pack and submitted:
        expected = ['series']
    elif submitted and not single:
        expected = ['series', 'season', '2' if strategy == 'off' else '1']
    else:
        expected = ['series'] if title_pack and strategy == 'pause' else ['series', 'season']
        if strategy == 'control':
            expected.append('1')
        expected.extend(['2', '3'])
    assert requests() == [expected] * 3 + [[]]

    if strategy == 'pause' and single:
        query('mutation{pauseWantedItem(id:"w3"){id}}')
        before = states()
        assert before['w3'][0] == 'paused'
        query('mutation{resumeWantedItem(id:"w1"){id}}')
        wait(lambda: states()['w1'][0] == 'grabbed', 25)
        assert requests() == [expected + ['1']] * 3 + [[]]
        assert [params['nzbname'] for params, _ in servers[0].adds] == [[stem]]
        assert all(states()[key] == before[key] for key in ('w2', 'w3'))
        print('Exact resume', states())
