"""Exercise a detached Sunny library without any refresh after fixture setup."""
import http.client
import json
from pathlib import Path
import runpy


def detach(client):
    connection = http.client.HTTPConnection('127.0.0.1', 8096, timeout=8)
    try:
        connection.request('DELETE', '/Library/VirtualFolders?name=legacy&refreshLibrary=false',
                           headers={'Authorization': client.authorization})
        assert connection.getresponse().status == 204
    finally:
        connection.close()
    assert [folder['Name'] for folder in client.api('/Library/VirtualFolders')] == ['family']


def snapshot(root):
    return {p: (p.stat().st_ctime_ns, p.stat().st_size) for p in [root, *root.rglob('*')]}


def scope_checks(tool, call, before, config, targets):
    namespace = tool['main'].__globals__
    connect = namespace['connect']
    api = connect(json.loads(config.read_text()))

    def tagged(image):
        series = image['series'][0]
        rows = api(f"/Shows/{series}/Episodes?userId={image['admin']}&fields=Tags")['Items']
        return {row['Id'] for row in rows if image['tag'] in row['Tags']}

    posts = []
    mode = 'omit'

    def intercept(settings):
        request = connect(settings)

        def send(path, body=None):
            assert not path.startswith('/Items?Recursive')
            result = request(path, body)
            if body is not None:
                posts.append(path)
                if mode == 'interrupt':
                    raise ConnectionResetError('response lost after successful POST')
            elif path.startswith('/Shows/'):
                if mode == 'omit' or (mode == 'subset' and posts):
                    result['Items'] = [r for r in result['Items'] if r['Id'] != targets[1]]
                    result['TotalRecordCount'] = len(result['Items'])
            return result
        return send

    plan = call()
    namespace['connect'] = intercept
    try:
        call(fail=True)
        call('--apply', plan['digest'], fail=True)
        assert not posts and not before.exists()
        for mode, count in [('interrupt', 1), ('subset', 2)]:
            plan = call()
            if mode == 'interrupt':
                try:
                    call('--apply', plan['digest'])
                except ConnectionResetError:
                    pass
                else:
                    raise AssertionError('interruption not reached')
            else:
                call('--apply', plan['digest'], fail=True)
            image = json.loads(before.read_text())
            touched = ['/Items/' + key for key in targets[:count]]
            assert posts == touched
            assert tagged(image) == set(targets[:count])
            if mode == 'subset':
                # The controller hides the second real linkage. Even if the
                # requested scope also omitted it, the SQL join must veto it.
                partial = dict(image, receipts=image['receipts'][:1])
                try:
                    tool['scope'](intercept(json.loads(config.read_text())), Path('/probe/data/data/jellyfin.db'),
                                  partial, applied=True)
                except ValueError as exc:
                    assert str(exc) == 'database tag scope mismatch'
                else:
                    raise AssertionError('unreported extra database linkage')
            mode = 'recover'
            call('--undo')
            call('--undo')
            assert posts == touched * 2 and not tagged(image)
            for uid, policy in image['users'].items():
                assert api('/Users/' + uid)['Policy'] == policy
            before.rename(f'failed-{count}.json')
            posts.clear()
            print(f'Rolled back {count} item POST(s), zero policy writes', flush=True)
    finally:
        namespace['connect'] = connect


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    modules = tests.parent / 'modules'
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](tests / 'media-custody-sunny.py', [
        Path(__file__), tests / 'media-custody-history.py', tests / 'media-custody-visibility.py',
        modules / 'media-custody-sunny.py', modules / 'media-custody-reconcile.py'])
