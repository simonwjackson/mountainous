"""Daily claim, isolation checks and evidence publication."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

import acquisition
# Keep the disposable drill entry points available to existing VM checks.
from acquisition import (HOST, BaseHTTPRequestHandler, Manifest, Source, ThreadingHTTPServer,
                         await_ready, generate, playback_proof, request, service, serving,
                         setup_downloader, setup_jellyfin, setup_scryer)


def require_space(filesystem, free):
    if filesystem not in {"bcachefs", "ext4", "btrfs", "zfs", "xfs"} or free < 102 * 1024**3:
        raise RuntimeError("fixture needs disk with 100 GiB reserve and 2 GiB for Jellyfin")


def verify_storage(path):
    filesystem = subprocess.check_output(["findmnt", "-n", "-o", "FSTYPE", "-T", path], text=True, timeout=3).strip()
    require_space(filesystem, shutil.disk_usage(path).free)


def verify_vpn():
    vpn = Path('/run/netns/vpn')
    if not vpn.exists() or not vpn.samefile('/proc/self/ns/net'):
        raise RuntimeError('not in vpn')
    routes = json.loads(subprocess.check_output(['ip', '-j', 'route', 'show', 'default'], timeout=3))
    if not routes or any(r['dev'] != 'wg-vpn' for r in routes):
        raise RuntimeError('no vpn route')


def exercise(root, claim):
    return acquisition.exercise(root, claim, verify_vpn)


def run(*, rehearsal=False):
    verify_vpn()
    state = Path('/var/lib/media-rehearsal' if rehearsal else '/var/lib/media-fixture')
    verify_storage(state)
    start = int(time.time())
    day = start // 86400 * 86400
    # A permanent claim is safer than repeating an ambiguous submission.
    # A repair rehearsal cannot replace a failed day's request or earn credit.
    name = f'rehearsal-{time.time_ns()}' if rehearsal else str(day)
    claim = state / f'{name}.started'
    if claim.exists() or (state / f'{name}.json').exists():
        raise RuntimeError('daily request already claimed')
    with tempfile.TemporaryDirectory(dir=state) as tmp:
        os.environ["TMPDIR"] = tmp
        proof = exercise(Path(tmp), claim)
    if Path(tmp).exists():
        raise RuntimeError('fixture cleanup incomplete')
    finished = int(time.time())
    tmpfile = state / f'{name}.pending'
    tmpfile.write_text(json.dumps(dict(started=start, finished=finished, **proof)))
    tmpfile.replace(state / f'{name}.json')


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--rehearsal', action='store_true')
    run(rehearsal=parser.parse_args().rehearsal)
