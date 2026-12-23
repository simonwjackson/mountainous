#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Disposable guest: verified copy from importer-owned staging."""
import ctypes
import hashlib
import os
import stat

name = 'S01E01.mkv'
episode = b'episode01'
libc = ctypes.CDLL(None, use_errno=True)
NOREPLACE, EXCHANGE = 1, 2


def rename(src, old, dst, new, flags):
    if libc.renameat2(src, old.encode(), dst, new.encode(), flags):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def directory(path):
    return os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)


def snapshot(fd):
    info = os.fstat(fd)
    assert stat.S_ISREG(info.st_mode) and info.st_nlink == 1
    return info.st_dev, info.st_ino, os.pread(fd, info.st_size, 0)


def inspect(parent):
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        return snapshot(fd)
    finally:
        os.close(fd)


def stage(peer):
    os.umask(0o027)
    staging = directory('/staging')
    old = os.open(name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o640, dir_fd=staging)
    assert os.write(old, episode) == len(episode)
    peer.sendall(b's')
    assert peer.recv(1) == b'm'
    assert os.pwrite(old, b'episode02', 0) == len(episode)
    os.close(old)
    peer.sendall(b'y')


def publish(staging, target, size, digest):
    # The donor is never a rename operand. Only the custodian's verified
    # copy crosses the publication boundary.
    data = inspect(staging)[2]
    temp = '.incoming'
    fd = os.open(temp, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o640, dir_fd=target)
    try:
        assert os.write(fd, data) == len(data)
        copied = snapshot(fd)
        if os.fstat(fd).st_size != size or len(copied[2]) != size:
            raise ValueError('size')
        if hashlib.sha256(copied[2]).digest() != digest:
            raise ValueError('digest')
        rename(target, temp, target, name, NOREPLACE)
    except Exception:
        os.unlink(temp, dir_fd=target)
        raise
    finally:
        os.close(fd)
    return copied


def migrate(peer, live):
    # Known-good manifest, independent of the donor's current contents.
    size, digest = len(episode), hashlib.sha256(episode).digest()
    staging, target = directory('/staging'), directory(live)
    assert peer.recv(1) == b's'
    donor = inspect(staging)
    managed = publish(staging, target, size, digest)
    assert donor[:2] != managed[:2] and managed[2] == episode
    assert inspect(target) == managed and inspect(staging) == donor
    print('migration: verified independent copy', donor, managed)

    try:
        publish(staging, target, size, digest)
    except FileExistsError:
        assert inspect(target) == managed and inspect(staging) == donor
        print('migration: EEXIST preserved donor and destination')
    else:
        raise AssertionError('replaced managed inode')

    peer.sendall(b'm')
    assert peer.recv(1) == b'y'
    changed = inspect(staging)
    assert changed == (*donor[:2], b'episode02') and inspect(target) == managed
    try:
        publish(staging, target, size, digest)
    except ValueError as exc:
        assert str(exc) == 'digest'
        assert inspect(staging) == changed and inspect(target) == managed
        assert '.incoming' not in os.listdir(target)
        print('migration: rejected changed donor before rename', changed, managed)
    else:
        raise AssertionError('accepted stale manifest')
