"""Library routing regression for the isolated media-scryer-background fixture."""
import time


def routing(query, mutate, library, servers, db, seed, cursor, requests, receipts, states, wait):
    def entries(providers):
        return [dict(indexerId=p.indexer, enabled=True, priority=1, categories=[]) for p in providers]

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
    inherited(1)
    assert not receipts() and not db.execute('SELECT 1 FROM indexer_search_runs LIMIT 1').fetchone()

    # updateLibrary replaces settings. This fresh library has no other overrides.
    mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=library,
           settings=dict(indexerRouting=entries(servers[:3]))), 'id')
    automatic = {p.indexer for p in servers[:3]}
    assert {p['indexerId'] for p in override() if p['enabled']} == automatic and facet() == default
    query('mutation{resumeWantedItem(id:"w1"){id}}')
    wait(lambda: states()['w1'][1] is not None, 30)
    assert {provider for key, provider in receipts() if key == 'episode:e1'} == automatic
    assert requests() == [['1'], ['1'], ['1'], []]
    print('Override', requests(), states())
    for server in servers:
        server.searches.clear()
    mutate('updateLibrary', 'UpdateLibraryInput', dict(libraryId=library, settings={}), 'id')
    # A full wrap would leave the cursor at e1. Retire it to witness the next walk.
    query('mutation{pauseWantedItem(id:"w1"){id}}')
    inherited(2)
