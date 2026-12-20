#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Guest only. Test Linux DAC at the last instruction before each move."""
import ctypes
import errno
import os
from pathlib import Path
import pwd
import socket
import stat


anchor = Path('/anchor')
tree = anchor / 'private'
live, trash = tree / 'Season', tree / 'Recycle'
legacy = anchor / 'legacy'
name = 'S01E01.mkv'
episode = b'episode01'
accounts = {u: pwd.getpwnam(u) for u in ('custodian', 'jellyfin', 'importer')}
libc = ctypes.CDLL(None, use_errno=True)
NOREPLACE, EXCHANGE = 1, 2


def rename(src, old, dst, new, flags):
    if libc.renameat2(src, old.encode(), dst, new.encode(), flags):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def become(user):
    account = accounts[user]
    os.setgroups([])
    os.setgid(account.pw_gid)
    os.setuid(account.pw_uid)
    assert os.getresuid() == (account.pw_uid,) * 3 and os.getuid() != 0
    assert 'CapEff:\t0000000000000000' in Path('/proc/self/status').read_text()


def create(path, data, mode=0o640):
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode)
    assert os.write(fd, data) == len(data)
    os.close(fd)


def directory(path):
    return os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)


def check_private(path):
    info = path.lstat()
    assert info.st_uid == accounts['custodian'].pw_uid
    assert info.st_gid == accounts['custodian'].pw_gid
    assert info.st_mode in (stat.S_IFDIR | 0o750, stat.S_IFREG | 0o640)
    assert not {'system.posix_acl_default', 'system.posix_acl_access'} & set(os.listxattr(path))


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


def denied(operation, *args, **kwargs):
    try:
        operation(*args, **kwargs)
    except PermissionError as exc:
        assert exc.errno in (errno.EACCES, errno.EPERM)
    else:
        raise AssertionError((operation, args))


def competitor(peer):
    # Open independently, before preview. Keep these descriptors across moves.
    assert peer.recv(1) == b'o'
    dirs = {p: directory(p) for p in (Path('/'), anchor, tree, live, trash, legacy)}
    assert inspect(dirs[live])[2] == episode
    old = os.open(name, os.O_WRONLY, dir_fd=dirs[legacy])
    peer.sendall(b'y')
    while command := peer.recv(1):
        if command == b'w':
            denied(os.open, 'moved', os.O_WRONLY, dir_fd=dirs[legacy])
            denied(os.unlink, 'moved', dir_fd=dirs[legacy])
            assert os.pwrite(old, b'changed', 0) == 7
        else:
            src, dst = (live, trash) if command == b'd' else (trash, live)
            assert inspect(dirs[src])[2] == episode
            denied(os.open, name, os.O_WRONLY | os.O_TRUNC, dir_fd=dirs[src])
            denied(os.unlink, name, dir_fd=dirs[src])
            denied(rename, dirs[src], 'decoy', dirs[src], name, EXCHANGE)
            denied(os.open, name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, dir_fd=dirs[dst])
            for parent in (src, dst, tree, anchor):
                fd = dirs[parent.parent]
                denied(os.rename, parent.name, 'stolen', src_dir_fd=fd, dst_dir_fd=fd)
            for parent in (src, dst):
                denied(rename, dirs[tree], 'Other', dirs[tree], parent.name, EXCHANGE)
        peer.sendall(b'y')


def writer(peers):
    os.umask(0)
    for path in (tree, live, trash, tree / 'Other'):
        path.mkdir(mode=0o750)
    for parent in (live, trash):
        create(parent / 'decoy', b'impostor!')
    create(live / name, episode)
    root = Path('/')
    assert root.stat().st_uid == 0 and not root.stat().st_mode & 0o022
    assert not any('posix_acl' in key for key in os.listxattr(root))
    for path in (anchor, tree, *tree.rglob('*')):
        check_private(path)

    def barrier(command):
        for peer in peers:
            peer.sendall(command)
        for peer in peers:
            assert peer.recv(1) == b'y'

    # Separate negative control: a writable open file description survives
    # lockdown and rename. A directory descriptor does not confer that power.
    legacy.mkdir(mode=0o770)
    create(legacy / name, b'initial', 0o660)
    barrier(b'o')
    previous = directory(legacy)
    before = inspect(previous)
    legacy.chmod(0o750)
    (legacy / name).chmod(0o640)
    rename(previous, name, previous, 'moved', NOREPLACE)
    barrier(b'w')
    assert (legacy / 'moved').stat().st_ino == before[1]
    assert (legacy / 'moved').read_bytes() == b'changed'
    print('legacy: stale writable fd changed moved bytes; directory-only mutation denied')

    a, b = directory(live), directory(trash)
    pinned = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=a)
    preview = snapshot(pinned)
    assert preview[2] == episode
    for src, dst, phase in ((a, b, b'd'), (b, a, b'r')):
        assert inspect(src) == preview and name not in os.listdir(dst)
        barrier(phase)
        rename(src, name, dst, name, NOREPLACE)
        assert name not in os.listdir(src) and inspect(dst) == snapshot(pinned) == preview
        for path, fd in ((live, a), (trash, b)):
            assert os.path.samestat(path.stat(), os.fstat(fd))
        print('recycle' if src == a else 'restore', preview, 'both readers denied')
        if src == a:
            # Inject a late collision as the only authorized writer.
            create(live / name, b'occupied!')
            occupied = inspect(a)
            try:
                rename(b, name, a, name, NOREPLACE)
            except FileExistsError:
                assert inspect(b) == preview and inspect(a) == occupied
                print('restore EEXIST; preserved both', preview, occupied)
            else:
                raise AssertionError('clobbered')
            rename(a, name, a, 'saved', NOREPLACE)


if __name__ == '__main__':
    if not __debug__ or Path('/etc/sole-writer-vm-only').read_text() != 'disposable':
        raise SystemExit('requires test VM and assertions')
    assert len({a.pw_uid for a in accounts.values()}) == 3
    children = {}
    for user in ('jellyfin', 'importer'):
        controller, reader = socket.socketpair()
        pid = os.fork()
        if not pid:
            controller.close()
            for inherited in children.values():
                inherited.close()
            become(user)
            competitor(reader)
            os._exit(0)
        reader.close()
        children[pid] = controller
    become('custodian')
    writer(children.values())
    for pid, peer in children.items():
        peer.close()
        assert os.waitpid(pid, 0)[1] == 0
