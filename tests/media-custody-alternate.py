"""Alternate Simon pairing: scoped proof against real controller rows."""
from pathlib import Path
import json
import uuid


def refuse(fn):
    try:
        fn()
    except ValueError:
        return
    raise AssertionError('unsafe alternate allowed')


def checks(main, args, client, base, ids, audit, new):
    old, current, sibling = ids
    refuse(lambda: main(args))
    options = args[:-2] + ['--alternate', old]
    assert main(options)['items'][0]['exception'] == 'renamed'
    audit['files'].clear()
    audit['unmanagedJellyfin'] = [str(new)]
    Path('audit').write_text(json.dumps(audit))
    refuse(lambda: main(options))
    options += ['--unbound', old]
    assert main(options)['items'][0]['exception'] == 'missing-scryer-binding'
    alias = new.with_suffix('.alias')
    new.rename(alias)
    try:
        new.symlink_to(alias)
        refuse(lambda: main(options))
    finally:
        new.unlink()
        alias.rename(new)
    rows = client.api(base + '&fields=Path,ProviderIds')['Items']
    choose = main.__globals__['alternate_candidate']
    assert choose(rows, old)['Id'] == current
    candidate, = [r for r in rows if r['Id'] == current]
    refuse(lambda: choose(rows + [dict(candidate, Id=uuid.uuid4().hex)], old))
    for change in (dict(Name='different'), dict(RunTimeTicks=1), dict(ProviderIds={}),
                   dict(ProviderIds={'Tvdb': '0'}), dict(ProviderIds={'Tvdb': '123'})):
        refuse(lambda: choose([dict(r, **change) if r['Id'] == current else r for r in rows], old))
    conflict = [dict(r, ProviderIds=dict(r['ProviderIds'], Tmdb=str(i + 1))) for i, r in enumerate(rows)]
    refuse(lambda: choose(conflict, old))
    print('Rejected ambiguous, conflicting, unacknowledged and symlinked alternates.')
    return options
