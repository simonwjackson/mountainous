"""Refresh an exact manifest to a mixed manifest with the same synthetic admin session."""
import json
import os
from pathlib import Path
import runpy
import uuid


def transition(client, admin, series, old, new, ids, active):
    tool = runpy.run_path('media-custody-sunny.py')
    records = runpy.run_path('media-custody-history.py')['records']
    os.umask(0o077)
    connection = dict(url='http://127.0.0.1:8096', api_key=client.authorization.split('Token="')[1].rstrip('"'))
    Path('connection').write_text(json.dumps(connection))
    api = tool['connect'](connection)
    assert api('/Users/Me')['Id'] == admin
    base = f'/Shows/{series}/Episodes?userId={admin}'
    alternate, alternate_dest, exact_dest, exact = ids
    legacy = old.with_name('First S01E02.mp4')
    real = new.with_name(legacy.name)
    stale, dest, stale2 = [str(uuid.UUID(key)).upper() for key in (exact, exact_dest, alternate)]
    audit = dict(stale=[dict(item=stale, candidate=dest, path=str(legacy), savedUserData=records(stale),
                             destinationUserData=records(dest)), dict(item=stale2, candidate=None, path=str(old))],
                 disk={str(file): file.stat().st_size for file in (new, real)}, unmanagedJellyfin=[str(new)],
                 files={str(real): dict(valid=True, title='t', id='f', role='primary', jellyfin=[dest], episodes=['e'])},
                 titles={'t': dict(name=new.parent.parent.name, folder=str(new.parent.parent), facet='series',
                                   library='lib', owned=True)}, episodes={'e': dict(title='t', files=['f'])})
    Path('audit').write_text(json.dumps(audit))
    args = ['--database', '/probe/data/data/jellyfin.db', '--config', 'connection', '--series', series,
            '--audit', 'audit', '--admin', admin, '--item', exact]

    def stage(path):
        plan = tool['main'](args)
        tool['main'](args + ['--manifest', str(path), '--digest', plan['digest']])
        return json.loads(path.read_text())

    def check(hidden):
        result = api(base)
        assert {r['Id'] for r in result['Items']} == set(ids) - hidden
        assert result['TotalRecordCount'] == len(ids) - len(hidden)

    previous = active.with_name('previous')
    proposed = active.with_name('proposed')
    baseline = stage(active)
    check({exact})
    args.extend(['--alternate', alternate, '--unbound', alternate])
    try:
        stage(proposed)
    except ValueError as exc:
        assert str(exc) == 'controller scope mismatch'
    else:
        raise AssertionError('filtered controller authorized an incomplete plan')
    assert not proposed.exists()
    active.rename(previous)
    try:
        check(set())
        updated = stage(proposed)
        assert updated['Episodes'][:1] == baseline['Episodes']
        assert updated['Episodes'][1]['Alternate']['MissingScryerBinding']
    finally:
        previous.replace(active)
    check({exact})
    previous.write_bytes(active.read_bytes())
    proposed.replace(active)
    check({exact, alternate})
    previous.replace(active)
    check({exact})
    print('Admin session: exact 3, full 4, restored 3, mixed 2, rollback 3')
