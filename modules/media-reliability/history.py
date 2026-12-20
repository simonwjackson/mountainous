"""Read only the private watchdog result. Never export its contents."""
import json
import os
from pathlib import Path
import stat
import subprocess

ROOT = Path('/var/lib/media-history-watch')
MAX_AGE = 35 * 60


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError('duplicate field')
    return result


def read_status():
    directory = os.open(ROOT, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory)
        if info.st_uid != os.getuid() or info.st_mode != stat.S_IFDIR | 0o700:
            raise ValueError('unsafe directory')
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        with os.fdopen(os.open('status.json', flags, dir_fd=directory), 'rb') as stream:
            info = os.fstat(stream.fileno())
            if (info.st_uid != os.getuid() or info.st_mode != stat.S_IFREG | 0o600
                    or info.st_nlink != 1 or info.st_size > 4096):
                raise ValueError('unsafe status')
            data = stream.read(4097)
            if len(data) > 4096:
                raise ValueError('oversize status')
            return json.loads(data.decode(), object_pairs_hook=unique)
    finally:
        os.close(directory)


def service_ok():
    output = subprocess.check_output(
        ['systemctl', 'show', '-p', 'LoadState,ActiveState,Result', 'media-history-watch.service'],
        text=True, timeout=3)
    return dict(line.split('=', 1) for line in output.splitlines()) == {
        'LoadState': 'loaded', 'ActiveState': 'inactive', 'Result': 'success'}


def fault_since(now, active):
    try:
        status = read_status()
        checked = status['checkedAt']
        if (type(status['version']) is not int or status['version'] != 1
                or type(checked) is not int or not 0 < checked <= now):
            return now
        fields = {'version', 'checkedAt', 'state'}
        if status['state'] == 'unknown' and status.keys() == fields:
            return checked
        counts = {'protectedKeys', 'missingKeys', 'identityDrift'}
        if status.keys() != fields | counts or any(type(status[k]) is not int for k in counts):
            return now
        protected = status['protectedKeys']
        missing, drift = status['missingKeys'], status['identityDrift']
        if not (protected > 0 and 0 <= missing <= protected and 0 <= drift <= protected):
            return now
        if missing or drift:
            return checked if status['state'] == 'alert' else now
        if status['state'] != 'ok':
            return now
        if now - checked > MAX_AGE:
            return checked + MAX_AGE + 1
        if active('media-history-watch.timer') and service_ok():
            return None
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError, RecursionError):
        pass
    return now
