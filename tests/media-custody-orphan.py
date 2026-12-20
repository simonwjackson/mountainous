"""Exercise a detached Sunny library without any refresh after fixture setup."""
import http.client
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


if __name__ == '__main__':
    tests = Path(__file__).resolve().parent
    modules = tests.parent / 'modules'
    runpy.run_path(str(tests / 'media-custody-history.py'))['sandbox'](tests / 'media-custody-sunny.py', [
        Path(__file__), tests / 'media-custody-history.py', tests / 'media-custody-visibility.py',
        modules / 'media-custody-sunny.py', modules / 'media-custody-reconcile.py'])
