"""Check-only Simon Movies analogue in the private background fixture."""
import time
from unittest.mock import patch

import acquisition
from scryer_routing import common, entries


def missing_movie(root, query, mutate, library, folder, servers, db, restart, wait, case, stem):
    name = 'Simon Movies'
    settings = dict(qualityProfileId='1080p', requestQualityProfileIds=['1080p', '4k'],
                    nfoWriteOnImport=False, importMode='HARDLINK_OR_COPY', setPermissionsLinux=True,
                    folderChmod='775', indexerRouting=entries(servers[3:]))
    mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=library, name=name, settings=settings), 'id')
    other = root / 'family'
    other.mkdir()
    mutate('createLibrary', 'CreateLibraryInput', dict(facet='MOVIE', name='Family Movies',
           roots=[dict(path=str(other), isDefault=True)], settings=dict(indexerRouting=entries(servers[2:]))), 'id')

    def add(title):
        return mutate('addTitle', 'AddTitleInput', dict(name=title, year=2020, libraryId=library,
                      facet='MOVIE', monitored=True, tags=[], options=dict(rootFolderId=folder)), 'title{id}')['title']['id']

    title = add('Unzen Signals')
    witness = add('Island Beacon')
    old = '2020-01-01T00:00:00Z'
    with db:
        db.execute('UPDATE titles SET created_at=?', (old,))
        db.execute("""INSERT INTO wanted_items(id,title_id,media_type,status,last_search_at,created_at,updated_at)
                   VALUES('lost',?,'movie','completed',?,?,?),('other',?,'movie','wanted',NULL,?,?)""",
                   (title, old, old, old, witness, old, old))

        db.execute("""INSERT INTO history_events(id,event_type,title_id,message,occurred_at,created_at)
                   VALUES('prior','import_completed',?,'Synthetic previous import',?,?)""", (title, old, old))

    def stored():
        return {(scope, key): value for scope, key, value in db.execute('''
            SELECT v.scope_id,d.key_name,v.value_json FROM settings_values v
            JOIN settings_definitions d ON d.id=v.setting_definition_id
            WHERE v.scope_id IN (SELECT id FROM libraries)''')}

    def state():
        return db.execute("SELECT status,last_search_at FROM wanted_items WHERE id='lost'").fetchone()

    def coverage():
        return set(db.execute('SELECT indexer_id,fingerprint,searched_at FROM scope_indexer_coverage WHERE scope_key=?',
                              ('title:' + title,)))

    def searches():
        return [[p['q'][0] for p in s.searches] for s in servers]

    def check_settings(routed):
        assert common.routing_state(query, 'Family Movies') == family
        assert list(db.execute('SELECT id,name,facet FROM libraries ORDER BY id')) == libraries
        current = stored()
        assert current.keys() == initial.keys()
        assert {k for k in current if initial[k] != current[k]} == ({(library, 'indexer.routing')} if routed else set())
        assert db.execute('SELECT monitored FROM titles WHERE id=?', (title,)).fetchone() == (1,)
        assert db.execute("SELECT title_id FROM history_events WHERE id='prior'").fetchone() == (title,)

    def empty():
        for table in ('media_files', 'pending_releases', 'download_submissions'):
            assert not db.execute(f'SELECT 1 FROM {table} WHERE title_id=?', (title,)).fetchone()
        assert not any(s.adds for s in servers)

    family = common.routing_state(query, 'Family Movies')
    libraries = list(db.execute('SELECT id,name,facet FROM libraries ORDER BY id'))
    initial = stored()
    assert common.library_overrides(common.routing_state(query, name)['library']['settings']) == settings
    assert state() == ('completed', old) and not coverage()
    empty()
    if case == 'covered':
        # Populate native receipts without a matching release or fallback.
        receipt = common.add_indexers(query, name, entries(servers[:3]))
        query('mutation{resumeWantedItem(id:"other"){id}}')
        wait(lambda: db.execute('SELECT count(*) FROM scope_indexer_coverage').fetchone() == (6,), 30)
        assert len(coverage()) == 3 and state()[0] == 'completed'
        assert all(sorted(q) == ['Island Beacon', 'Unzen Signals'] for q in searches()[:3])
        common.rollback_indexers(query, receipt)
        for server in servers:
            server.searches.clear()
    empty()
    prior = coverage()
    stamp = state()[1]
    paused = not case.endswith('control')
    expected = ('paused' if paused else 'completed', stamp)
    if paused:
        query('mutation{pauseWantedItem(id:"lost"){id}}')
    assert state() == expected
    restart()
    job = query('mutation{triggerJob(jobKey:BACKGROUND_LIBRARY_REFRESH_MOVIES){id}}')['triggerJob']['id']
    wait(lambda: any(r['id'] == job and r['status'] == 'COMPLETED' for r in
         query('{recentJobRuns{id status}}')['recentJobRuns']), 25)
    assert state() == expected and coverage() == prior and not any(searches())
    empty()
    check_settings(False)
    servers[1].offer = 'Unzen.Signals.2020'
    receipt = common.add_indexers(query, name, entries(servers[:3]))
    check_settings(True)
    if case.startswith(('rss-', 'auto-')):
        offer(case, title, servers, query, mutate, wait, paused)
        if paused:
            assert state() == expected and coverage() == prior and not any(searches())
            empty()
            assert not db.execute('SELECT 1 FROM downloads').fetchone()
            assert not db.execute('SELECT 1 FROM download_queue_commands').fetchone()
            assert not query('{downloadQueue(includeAllActivity:true){__typename}}')['downloadQueue']
        else:
            assert [p['nzbname'] for s in servers for p, _ in s.adds] == [[stem]]
            assert list(db.execute('SELECT title_id FROM download_submissions')) == [(title,)]
            assert list(db.execute('SELECT origin FROM downloads')) == [('scryer_submission',)]
        print(case, state(), searches())
        check_settings(True)
        common.rollback_indexers(query, receipt)
        check_settings(False)
        return
    query('mutation{resumeWantedItem(id:"other"){id}}')
    if not prior:
        wait(lambda: db.execute("SELECT last_search_at FROM wanted_items WHERE id='other'").fetchone()[0], 25)
    if paused:
        time.sleep(3)  # allow the asynchronous walk to finish
        assert searches() == ([[]] * 4 if prior else [['Island Beacon']] * 3 + [[]])
        assert state() == expected and coverage() == prior
        empty()
        query('mutation{resumeWantedItem(id:"lost"){id}}')
    if prior:
        time.sleep(8)
        assert state() == ('wanted', stamp) and coverage() == prior and not any(searches())
        empty()
        job = mutate('triggerAcquisitionSearch', 'TriggerAcquisitionSearchInput',
                     dict(titleId=title, intent='AUTOMATIC'), 'id')['id']
        wait(lambda: query('query($id:ID!){acquisitionSearchJob(id:$id){state grabbedCount}}',
             dict(id=job))['acquisitionSearchJob'] == dict(state='COMPLETED', grabbedCount=1), 30)
        assert searches() == [['Unzen Signals']] * 3 + [[]]
    else:
        wait(lambda: state()[0] == 'grabbed', 25)
        assert all(sorted(q) == ['Island Beacon', 'Unzen Signals'] for q in searches()[:3])
    assert not searches()[3]
    assert [p['nzbname'] for s in servers for p, _ in s.adds] == [[stem]]
    assert list(db.execute('SELECT title_id FROM download_submissions')) == [(title,)]
    print(case, 'after dispatch', state(), searches())
    check_settings(True)
    common.rollback_indexers(query, receipt)
    check_settings(False)
    assert list(db.execute('SELECT title_id FROM download_submissions')) == [(title,)]


def offer(case, title, servers, query, mutate, wait, paused):
    if case.startswith('rss-'):
        # Only a subset of providers may be due. Serve one matching item total.
        feed = dict(offer=servers[1].offer)
        for server in servers[:3]:
            server.rss = feed
        result = query('mutation{triggerRssSync{releasesFetched releasesMatched releasesGrabbed releasesHeld}}')['triggerRssSync']
        assert result.pop('releasesFetched') and not feed, 'no matching fixture feed polled'
        print(result)
        assert result == dict(releasesMatched=1, releasesGrabbed=int(not paused), releasesHeld=0), result
        assert not any(s.searches for s in servers)
        return

    def trigger():
        return mutate('triggerAcquisitionSearch', 'TriggerAcquisitionSearchInput',
                      dict(titleId=title, intent='AUTOMATIC'), 'id')['id']

    if paused:
        # setup_scryer hides GraphQL error details. Observe this single response
        # without retrying the mutation or accepting an unrelated refusal.
        request = acquisition.request

        def observe(*args, **kwargs):
            result = request(*args, **kwargs)
            [error] = result['errors']
            assert error['extensions']['code'] == 'VALIDATION_ERROR' and 'paused' in error['message']
            print(error['message'])
            return result

        with patch.object(acquisition, 'request', observe):
            try:
                trigger()
            except ValueError as error:
                assert str(error) == 'Scryer refused mutation triggerAcquisitionSearch'
                return
            raise AssertionError('automatic search accepted while paused')

    job = trigger()
    wait(lambda: query('query($id:ID!){acquisitionSearchJob(id:$id){state grabbedCount}}',
         dict(id=job))['acquisitionSearchJob'] == dict(state='COMPLETED', grabbedCount=1), 30)
    assert [[p['q'][0] for p in s.searches] for s in servers] == [['Unzen Signals']] * 3 + [[]]
