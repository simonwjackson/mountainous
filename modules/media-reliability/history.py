"""Read only the private watchdog result. Never export its contents."""
import json
import os
from pathlib import Path
import stat
import subprocess
from time import monotonic, sleep, time

ROOT = Path('/var/lib/media-history-watch')
MAX_AGE = 35 * 60
START_TIMEOUT = 90  # media-history-watch.service TimeoutStartSec
PENDING = object()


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


def service_state(timeout=3):
    output = subprocess.check_output(
        ['systemctl', 'show', '-p', 'LoadState,ActiveState,Result,ExecMainStartTimestampMonotonic',
         'media-history-watch.service'], text=True, timeout=timeout)
    unit = unique([line.split('=', 1) for line in output.splitlines()])
    if unit['LoadState'] != 'loaded' or unit['Result'] != 'success':
        return 'failed'
    if unit['ActiveState'] == 'activating':
        started = int(unit['ExecMainStartTimestampMonotonic']) / 1_000_000
        if not (started > 0 and 0 <= monotonic() - started < START_TIMEOUT):
            return 'failed'
    return unit['ActiveState']


def status_fault(status, now):
    checked = status['checkedAt']
    if (type(status['version']) is not int or status['version'] != 1
            or type(checked) is not int or not 0 < checked <= now):
        return now
    fields = {'version', 'checkedAt', 'state'}
    if status['state'] == 'unknown' and status.keys() == fields:
        return PENDING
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
    return None


def fault_since(now, active):
    """Return the onset, None for verified success, or PENDING until the next poll."""
    fallback = now
    try:
        status = read_status()
        fault = status_fault(status, now)
        if fault is PENDING:
            fallback = status['checkedAt']
            if now - fallback >= START_TIMEOUT:
                return fallback
        elif fault is not None:
            return fault
        if not active('media-history-watch.timer'):
            return fallback
        state = service_state()
        overlap = state == 'activating'
        if overlap:
            deadline = monotonic() + 2
            while state == 'activating':
                remaining = deadline - monotonic()
                if remaining <= 0.1:
                    return PENDING
                sleep(0.1)
                remaining = deadline - monotonic()
                if remaining <= 0:
                    return PENDING
                try:
                    state = service_state(timeout=remaining)
                except subprocess.TimeoutExpired:
                    return PENDING
                if monotonic() >= deadline:
                    return PENDING
        if state == 'inactive':
            if fault is None and not overlap:
                return None
            # The oneshot can finish between the file and systemd reads.
            # Verify the final publication, never infer it from Result alone.
            publication = read_status()
            final = status_fault(publication, int(time()))
            if final is PENDING or (final is None and publication['checkedAt'] < fallback):
                return fallback
            return final
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError, RecursionError):
        pass
    return fallback
