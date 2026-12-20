#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Run only inside the disposable import VM."""
import ctypes
import errno
import os
from contextlib import ExitStack
from pathlib import Path
import resource
import secrets
import signal
import select
import socket
import struct
import subprocess
import sys
import tempfile
import time

import daily


def monitor(movies, stack):
    # FAN_OPEN_PERM blocks the importer after creation but before the first write.
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.fanotify_init(4, os.O_RDONLY)
    assert fd >= 0, ctypes.get_errno()
    stack.callback(os.close, fd)
    assert libc.fanotify_mark(fd, 0x11, ctypes.c_uint64(0x10000), -100, bytes(movies)) == 0, ctypes.get_errno()
    return fd


def interrupt(pid, movies, fd, cutoff):
    while select.select([fd], [], [], 90)[0]:
        _, _, _, _, _, target, owner = struct.unpack('IBBHQii', os.read(fd, 24))
        try:
            path = Path(os.readlink(f'/proc/self/fd/{target}'))
            if path.is_relative_to(movies) and path.suffix == '.tmp_import':
                assert Path(f'/proc/{owner}/cwd').samefile(movies.parent)
                if cutoff:
                    # Stop the supervisor so it cannot replace the worker before
                    # we inspect the interrupted copy. Linux sends SIGXFSZ on
                    # the first write beyond the worker's file size limit.
                    assert owner != pid
                    os.kill(pid, signal.SIGSTOP)
                    resource.prlimit(owner, resource.RLIMIT_FSIZE, (cutoff, cutoff))
                    worker = os.pidfd_open(owner)
                    try:
                        os.write(fd, struct.pack("iI", target, 1))
                        assert select.select([worker], [], [], 10)[0], "worker did not exit"
                    finally:
                        os.close(worker)
                else:
                    os.kill(owner, signal.SIGKILL)
                print('interrupt', path)
                os.kill(pid, signal.SIGKILL)
                return
            os.write(fd, struct.pack('iI', target, 1))
        finally:
            os.close(target)
    raise RuntimeError('no destination open')


def drill(root, fault, stack):
    movies = root / 'movies'
    movies.mkdir()
    subprocess.run(['mount', '-t', 'tmpfs', '-o', 'size=8M' if fault == 'full' else 'size=1G', 'tmpfs', movies], check=True)
    stack.callback(subprocess.run, ['umount', movies], check=True)
    downloads = root / 'downloads'
    downloads.mkdir()
    fixture = daily.generate(root)
    expected = fixture.read_bytes()
    source = daily.Source(fixture)
    news = stack.enter_context(daily.serving(source))
    server = daily.ThreadingHTTPServer((daily.HOST, 0), daily.Manifest)
    server.path = '/' + secrets.token_hex(24) + '.nzb'
    server.payload = source.nzb.encode()
    port = stack.enter_context(daily.serving(server))
    downloader, key = daily.setup_downloader(stack, root, news)
    scryer = stack.enter_context(ExitStack())
    graphql, mutate, library, folder = daily.setup_scryer(scryer, root, movies, downloader, key)
    children = Path('/proc/thread-self/children').read_text().split()
    [proc] = [p for pid in children if (p := Path('/proc', pid)).joinpath('comm').read_text().strip() == 'scryer']
    assert (proc / 'cwd').samefile(root)
    env = dict(entry.split('=', 1) for entry in (proc / 'environ').read_bytes().decode().split('\0')
               if entry.startswith('SCRYER_'))
    ballast = movies / '.ballast'
    if fault == 'full':
        assert movies.is_mount() and os.statvfs(movies).f_blocks * os.statvfs(movies).f_frsize == 8388608
        with ballast.open('wb') as file:
            os.posix_fallocate(file.fileno(), 0, 8388608)
            try:
                os.pwrite(file.fileno(), b'x', 8388608)
            except OSError as exc:
                assert exc.errno == errno.ENOSPC
            else:
                raise AssertionError('destination not full')
        assert os.statvfs(movies).f_bavail == 0
    else:
        watch = stack.enter_context(ExitStack())
        fd = monitor(movies, watch)
    job = mutate('addTitleAndQueueDownload', 'AddTitleInput', dict(
        name='Unzen Signals', year=2026, libraryId=library, facet='MOVIE', monitored=False, tags=[],
        options=dict(rootFolderId=folder), sourceHint=f'http://{daily.HOST}:{port}{server.path}',
        sourceKind='NZB_URL', sourceTitle=fixture.stem), 'title{id} downloadJobId reusedQueuedDownload')
    assert job['downloadJobId'] and not job['reusedQueuedDownload']
    title = job['title']['id']

    def history():
        return graphql('{importHistory{id sourcePath destPath status errorMessage titleId}}')['importHistory']

    def files():
        return graphql('query($id:ID!){title(id:$id){mediaFiles{filePath}}}', dict(id=title))['title']['mediaFiles']

    if fault == 'full':
        for _ in range(60):
            records = history()
            if records and records[0]['errorMessage']:
                break
            time.sleep(1)
        print('failure', records)
        [blocked] = records
        assert not files() and 'insufficient disk space' in blocked['errorMessage']
    else:
        with watch:
            cutoff = len(expected) // 2 if fault == 'mid-copy' else 0
            interrupt(int(proc.name), movies, fd, cutoff)
        scryer.close()
        [partial] = movies.rglob('*.tmp_import')
        assert partial.read_bytes() == expected[:cutoff]
        if fault == 'mid-copy':
            assert 0 < partial.stat().st_size == cutoff < len(expected)
    assert not list(movies.rglob('*.mp4'))
    [payload] = downloads.rglob('*.mp4')
    assert source.served and payload.read_bytes() == expected
    if fault == 'full':
        ballast.unlink()
        subprocess.run(['mount', '-o', 'remount,size=1G', movies], check=True)
    else:
        print(fault, 'verified prefix', cutoff, 'donor', len(expected))
        stack.enter_context(daily.service(root, ['scryer', '--data-dir', str(root / 'scryer')],
                                          int(env['SCRYER_BIND'].split(':')[1]), **env))
        daily.await_ready(lambda: graphql('{__typename}'), 'restart')
    start = time.monotonic()
    for _ in range(120):
        if files():
            break
        time.sleep(1)
    [record] = history()
    print(fault, 'after', time.monotonic() - start, 'seconds', record)
    assert record['status'] == 'COMPLETED' and record['titleId'] == title
    assert record['sourcePath'] == str(payload)
    if fault == 'full':
        assert proc.exists() and record['id'] == blocked['id']
    [media] = files()
    imported = Path(media['filePath']).resolve(strict=True)
    assert imported.is_relative_to(movies) and imported.read_bytes() == expected
    assert record['destPath'] == str(imported)
    assert [p for p in movies.rglob('*') if p.is_file()] == [imported]
    jellyfin = daily.setup_jellyfin(stack, root, movies)
    jellyfin('/Library/Refresh', {})
    for _ in range(50):
        items = jellyfin('/Items?Recursive=true&IncludeItemTypes=Movie&Fields=Path')['Items']
        if len(items) == 1 and items[0]['Path'] == str(imported):
            break
        time.sleep(1)
    [item] = items
    assert item['Path'] == str(imported)
    print(fault, job, daily.playback_proof(expected, jellyfin(f"/Videos/{item['Id']}/stream?Static=true", raw=True)))


if not __debug__ or not Path('/etc/import-drill-vm').exists():
    raise RuntimeError('requires disposable test VM with assertions enabled')
assert Path('/run/netns/vpn').samefile('/proc/self/ns/net') and socket.if_nameindex() == [(1, 'lo')]
with tempfile.TemporaryDirectory(dir="/var/lib") as tmp, ExitStack() as stack:
    os.environ['TMPDIR'] = tmp
    drill(Path(tmp), sys.argv[1], stack)
