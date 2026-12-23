#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3 iproute2 util-linux
"""Check-only, disposable Scryer: one fake episode file per destructive job."""
from contextlib import ExitStack
from importlib import import_module
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
from unittest.mock import patch

import scryer_routing as routing

background = import_module('media-scryer-background')


def seed(db, standby):
    [(title,)] = db.execute('SELECT id FROM titles')
    folder = Path(os.environ['HOME']) / 'series/Unzen Signals'
    folder.mkdir(exist_ok=True)
    path = folder / 'Unzen.Signals.S01E02.mkv'
    path.write_bytes(b'fixture')
    (folder / 'witness.txt').write_bytes(b'witness')
    with db:
        if standby:
            # Second synthetic snapshot as in scryer_routing.retained_pack.
            db.execute('DELETE FROM download_submission_episode_links')
            db.execute('DELETE FROM download_submissions')
        db.execute("""UPDATE wanted_items SET status=CASE WHEN id='w2' THEN 'completed' ELSE 'wanted' END,
                      grabbed_release=NULL""")
        db.execute('UPDATE titles SET folder_path=? WHERE id=?', (str(folder), title))
        db.execute('''INSERT INTO media_files(id,title_id,file_path,size_bytes,created_at)
                   VALUES ('target',?,?,7,'2020-01-01T00:00:00Z')''', (title, str(path)))
        db.execute("INSERT INTO file_episode_map VALUES ('target','e2',0,'primary')")
    db.execute('PRAGMA query_only=ON')
    return path


def exercise(case, query, mutate, servers, db, requests, states, restart, wait, release, stem):
    schema = query('{__schema{mutationType{fields{name}}}}')['__schema']
    print('mutations', [x['name'] for x in schema['mutationType']['fields'] if any(
        word in x['name'].lower() for word in ('file', 'delete', 'recycl', 'location', 'wanted', 'quarantine'))])
    for name in ('DeleteMediaFileInput', 'StartLocationOperationInput'):
        print(name, query('query($n:String!){__type(name:$n){inputFields{name}}}', dict(n=name)))
    fields = 'enabled path retentionDays validationError effectivePaths'
    if not query('{recycleBinSettings{' + fields + '}}')['recycleBinSettings']['enabled']:
        mutate('updateRecycleBinSettings', 'UpdateRecycleBinSettingsInput', dict(enabled=True), fields)
    settings = query('{recycleBinSettings{' + fields + '}}')['recycleBinSettings']
    print(case, settings)
    assert settings['enabled'] and not settings['path'] and not settings['validationError']
    recycle = Path(os.environ['HOME']) / 'series/.scryer-recycle'
    assert str(recycle) in settings['effectivePaths']
    standby = case == 'standby'
    if standby:
        servers[1].offer, servers[2].offer = release, release + '.COMPLETE'
        routing.common.add_indexers(query, 'Simon Series', routing.entries(servers[:3]))
        query('mutation{resumeWantedItem(id:"w1"){id}}')
        wait(lambda: all(s == 'grabbed' for s, _ in states().values()), 30)
        [(saved,)] = db.execute("SELECT release_title FROM pending_releases WHERE wanted_item_id='w1' AND status='standby'")
        print('saved', saved)
        for server in servers:
            server.offer = False
            server.searches.clear()
    path = seed(db, standby)

    def observe(step):
        print(step, 'title/episodes', list(db.execute('SELECT monitored FROM titles')),
              list(db.execute('SELECT id,monitored FROM episodes')), states(), requests(),
              [p['nzbname'] for p, _ in servers[0].adds], 'file', path.exists(),
              list(db.execute('SELECT id FROM media_files')), list(db.execute('SELECT * FROM file_episode_map')),
              query('{recycledItems{totalCount items{id originalPath}}}'))

    def empty_bin():
        assert query('{recycledItems{totalCount}}')['recycledItems']['totalCount'] == 0
        assert not recycle.is_symlink()
        contents = [p for p in recycle.rglob('*') if not p.is_dir()]
        print('bin files', contents)
        assert not contents

    observe('before')
    empty_bin()
    assert list(db.execute('SELECT * FROM file_episode_map')) == [('target', 'e2', 0, 'primary')]
    assert states()['w2'][0] == 'completed'
    if case in ('paused', 'standby'):
        query('mutation{pauseWantedItem(id:"w2"){id}}')
        assert states()['w2'][0] == 'paused'
    preview = query('''query{deleteMediaFilePreview(fileId:"target"){fingerprint typedConfirmationPrompt
                     totalFileCount mediaCount directoryCount samplePaths}}''')['deleteMediaFilePreview']
    print(preview)
    assert preview['totalFileCount'] == preview['mediaCount'] == 1 and not preview['directoryCount']
    assert preview['samplePaths'] == [str(path)] and path.read_bytes() == b'fixture'
    job = mutate('deleteMediaFile', 'DeleteMediaFileInput', dict(fileId='target', deleteFromDisk=case != 'keep',
                 previewFingerprint=preview['fingerprint'], typedConfirmation=preview['typedConfirmationPrompt']),
                 'jobRun{id}')['jobRun']['id']
    wait(lambda: any(j['id'] == job and j['status'] == 'COMPLETED' for j in
                     query('{recentJobRuns{id status}}')['recentJobRuns']), 20)

    def verify_deleted():
        assert path.exists() == (case == 'keep')
        assert not db.execute('SELECT 1 FROM media_files').fetchone()
        assert not db.execute('SELECT 1 FROM file_episode_map').fetchone()
        empty_bin()
        assert list(db.execute('SELECT monitored FROM titles')) == [(1,)]
        assert list(db.execute('SELECT monitored FROM episodes')) == [(1,)] * 3
        assert states()['w2'][0] == ('paused' if case in ('paused', 'standby') else 'completed')
        assert len(servers[0].adds) == int(standby)

    observe('completed')
    verify_deleted()
    assert (path.parent / 'witness.txt').read_bytes() == b'witness'
    restart()
    routing.refresh_series(query, wait)
    observe('refreshed')
    verify_deleted()
    if case == 'keep':
        return
    if not standby:
        servers[1].offer = 'Unzen.Signals.S01E02'
        routing.common.add_indexers(query, 'Simon Series', routing.entries(servers[:3]))
    query('mutation{resumeWantedItem(id:"w1"){id}}')
    wait(lambda: states()['w3'][1] if case == 'paused' else states()['w2'][0] == 'grabbed', 25)
    observe('sibling wake')
    if standby:
        assert not any(requests()) and len(servers[0].adds) == 2
        assert servers[0].adds[1][0]['nzbname'] == [saved] != servers[0].adds[0][0]['nzbname']
        return
    if case == 'paused':
        verify_deleted()
        assert all('2' not in row for row in requests())
        query('mutation{resumeWantedItem(id:"w2"){id}}')
        wait(lambda: states()['w2'][0] == 'grabbed', 25)
        observe('explicit resume')
    assert [p['nzbname'] for p, _ in servers[0].adds] == [[stem.replace('S01.', 'S01E02.')]]
    assert all('2' in row for row in requests()[:3])


if __name__ == '__main__':
    if not __debug__ or socket.gethostname() != 'aka':
        sys.exit(1)
    if not sys.argv[1:]:
        os.execvp('unshare', ['unshare', '-Urn', sys.executable, '-u', __file__, 'isolated'])
    assert sys.argv[1:] == ['isolated'] and socket.if_nameindex() == [(1, 'lo')]
    subprocess.run(['ip', 'link', 'set', 'lo', 'up'], check=True, timeout=3)
    for case in ('keep', 'control', 'paused', 'standby'):
        with tempfile.TemporaryDirectory(dir='/var/tmp') as tmp, ExitStack() as stack:
            free = shutil.disk_usage(tmp).free >> 30
            print('free GiB', free, 'interfaces', socket.if_nameindex())
            assert free >= 102
            env = dict(PATH=str(Path(background.OFFICIAL).parent) + ':' + os.environ['PATH'],
                       HOME=tmp, TMPDIR=tmp, TOKIO_WORKER_THREADS='2')
            with patch.dict(os.environ, env, clear=True), patch.object(routing, 'protect', exercise):
                assert shutil.which('scryer') == background.OFFICIAL
                background.drill(stack, Path(tmp), (case, 'S01'))
                assert shutil.disk_usage(tmp).free >= 102 * 1024**3
                print('PASS', case)
