"""One backup disk, held open from the check to the last write.

A name such as /dev/sdg is only the kernel's word for the disk that is there now.
When a USB disk drops off, the next disk can get its name, a member of the pool
too. So the name is used once, to open the disk. Its size and serial number are
then asked of that open handle, and every later read, write and mount goes
through it: the tools get /proc/self/fd/N, which is the handle and not a name.
When the disk drops off, the handle is dead, and all of them fail.

The kernel numbers each attachment (diskseq) and never uses a number twice. A
partition's handle has to answer with the number of the disk's handle.
"""

import contextlib
import ctypes
import errno
import fcntl
import os
import stat
import struct
import subprocess
import sys
import time
import uuid
from pathlib import Path

BLKRRPART = 0x125F
BLKGETSIZE64 = 0x80081272
BLKGETDISKSEQ = 0x80081280
FS_IOC_GETFSUUID = 0x80111500
SG_IO = 0x2285
EDGE = 4 << 20


class Problem(Exception):
    """Something the owner has to know. The text goes to the phone."""


def step(what):
    """Called before each step that changes a disk. The test holds it here."""
    print(f"+ {what}", file=sys.stderr, flush=True)


def by_id(config, serial, part=""):
    return f"/dev/disk/by-id/{config['idPrefix']}{serial}{config['idSuffix']}{part}"


def number(fd, request):
    return struct.unpack("Q", fcntl.ioctl(fd, request, bytes(8)))[0]


def filesystem_uuid(folder):
    """The UUID of the file system that is mounted at a folder, from the kernel."""
    fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
    try:
        answer = fcntl.ioctl(fd, FS_IOC_GETFSUUID, bytes(17))
        return str(uuid.UUID(bytes=answer[1:17])) if answer[0] == 16 else ""
    except OSError:
        return ""
    finally:
        os.close(fd)


# ------------------------------------------------------------- serial number


class ScsiRequest(ctypes.Structure):
    """sg_io_hdr of <scsi/sg.h>."""

    _fields_ = [
        ("interface_id", ctypes.c_int), ("direction", ctypes.c_int), ("cmd_len", ctypes.c_ubyte),
        ("mx_sb_len", ctypes.c_ubyte), ("iovec_count", ctypes.c_ushort), ("dxfer_len", ctypes.c_uint),
        ("dxferp", ctypes.c_void_p), ("cmdp", ctypes.c_void_p), ("sbp", ctypes.c_void_p),
        ("timeout", ctypes.c_uint), ("flags", ctypes.c_uint), ("pack_id", ctypes.c_int),
        ("usr_ptr", ctypes.c_void_p), ("status", ctypes.c_ubyte), ("masked_status", ctypes.c_ubyte),
        ("msg_status", ctypes.c_ubyte), ("sb_len_wr", ctypes.c_ubyte), ("host_status", ctypes.c_ushort),
        ("driver_status", ctypes.c_ushort), ("resid", ctypes.c_int), ("duration", ctypes.c_uint),
        ("info", ctypes.c_uint),
    ]


def ask(fd, command, length):
    """Sends a SCSI command that reads; its answer, or nothing when it is refused."""
    data, sense, cdb = (ctypes.create_string_buffer(n) for n in (length, 32, len(command)))
    cdb.raw = bytes(command)
    request = ScsiRequest(
        interface_id=ord("S"), direction=-3, cmd_len=len(command), mx_sb_len=32, dxfer_len=length,
        dxferp=ctypes.addressof(data), cmdp=ctypes.addressof(cdb), sbp=ctypes.addressof(sense), timeout=10000,
    )
    try:
        fcntl.ioctl(fd, SG_IO, request)
    except OSError:
        return b""
    return data.raw if request.status == 0 and request.host_status == 0 else b""


def serial_number(fd, ata):
    """The serial number that the disk behind the handle gives itself."""
    if not ata:
        page = ask(fd, [0x12, 1, 0x80, 0, 255, 0], 255)
        return page[4 : 4 + page[3]].decode("ascii", "replace").strip() if page else ""
    # IDENTIFY DEVICE through the USB bridge, as udev's ata_id asks it.
    for command in (
        [0xA1, 4 << 1, 0x0E, 0, 1, 0, 0, 0, 0, 0xEC, 0, 0],
        [0x85, 4 << 1, 0x0E, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0xEC, 0],
    ):
        answer = ask(fd, command, 512)
        words = answer[20:40]
        text = bytes(words[i ^ 1] for i in range(len(words))).decode("ascii", "replace").strip("\0 ")
        if text:
            return text
    return ""


# ------------------------------------------------------------- handles


class Handle:
    """An open block device. `path` names it for a tool that gets `fds`."""

    def __init__(self, fd):
        self.fd = fd
        self.path = f"/proc/self/fd/{fd}"
        self.fds = (fd,)
        self.rdev = os.fstat(fd).st_rdev

    def tool(self, *args, **kw):
        return subprocess.run(args, pass_fds=self.fds, text=True, check=False, **kw)

    def holds(self):
        """What is on it, as blkid's tags; nothing only when it is certainly empty.

        blkid answers 2 both for an empty device and for one that it could not
        read, so an empty one has to be readable. It answers 8 when two file
        systems claim the device. No answer but a clear one passes.
        """
        found = self.tool("blkid", "-p", "-o", "export", self.path, capture_output=True)
        if found.returncode == 0:
            return dict(line.split("=", 1) for line in found.stdout.splitlines() if "=" in line)
        if found.returncode == 2:
            size = number(self.fd, BLKGETSIZE64)
            try:
                if size and all(len(os.pread(self.fd, 65536, at)) == 65536 for at in (0, size - 65536)):
                    return {}
            except OSError:
                pass
        raise Problem(f"it is not clear what the disk holds (blkid says {found.returncode})")


class Disk(Handle):
    def __init__(self, fd, config, serial):
        super().__init__(fd)
        self.sys = Path(f"/sys/dev/block/{os.major(self.rdev)}:{os.minor(self.rdev)}")
        if not stat.S_ISBLK(os.fstat(fd).st_mode) or (self.sys / "partition").exists():
            raise Problem("this is not a whole disk")
        size = number(fd, BLKGETSIZE64)
        if size != config["bytes"]:
            raise Problem(f"the disk has {size} bytes, not {config['bytes']}")
        ata = config["idPrefix"].startswith("ata-")
        found = serial_number(fd, ata)
        if found != serial:
            raise Problem(f"the disk says its serial number is {found or 'unknown'}, not {serial}")
        self.sequence = number(fd, BLKGETDISKSEQ)

    def share(self):
        """Gives up the exclusive claim but keeps the disk open, and so its name.
        One step: the new handle takes the number of the old one."""
        plain = os.open(self.path, os.O_RDWR)
        os.dup2(plain, self.fd)
        os.close(plain)

    def attached(self):
        """Whether the disk behind the handle is still there. A disk that came
        back is another attachment, whatever name it has."""
        try:
            return int((self.sys / "diskseq").read_text()) == self.sequence
        except (OSError, ValueError):
            return False

    def dropped(self):
        """After an error, which can come before the kernel takes the disk away."""
        for _ in range(10):
            if not self.attached():
                return True
            time.sleep(1)
        return False

    def ranges(self):
        """Where the disk and each of its partitions begin and end, in bytes."""
        found = [(0, number(self.fd, BLKGETSIZE64))]
        for part in self.sys.resolve().glob("*/partition"):
            start, length = (int((part.parent / name).read_text()) * 512 for name in ("start", "size"))
            found.append((start, start + length))
        return found

    @contextlib.contextmanager
    def partition(self, flags=os.O_RDONLY):
        """The disk's first partition, proven to be of this same attachment."""
        parts = [p.parent for p in self.sys.resolve().glob("*/partition") if p.read_text().strip() == "1"]
        if not parts:
            raise Problem("the disk has no partition; it was not formatted for this")
        try:
            fd = os.open(f"/dev/{parts[0].name}", flags)
        except OSError as error:
            raise Problem(f"the disk's partition does not open: {error.strerror}") from error
        try:
            mode = os.fstat(fd).st_mode
            if not stat.S_ISBLK(mode) or number(fd, BLKGETDISKSEQ) != self.sequence or not self.attached():
                raise Problem("the partition belongs to another disk")
            if os.fstat(fd).st_rdev == self.rdev:
                raise Problem("the partition is the whole disk")
            yield Handle(fd)
        finally:
            os.close(fd)


@contextlib.contextmanager
def hold(config, serial, exclusive=False):
    """Opens the disk with this serial number, or says why not."""
    link = by_id(config, serial)
    if not Path(link).is_block_device():
        raise Problem("the disk is not attached")
    try:
        fd = os.open(link, os.O_RDWR | os.O_EXCL if exclusive else os.O_RDONLY)
    except OSError as error:
        # The kernel gives an exclusive handle only while nobody has the disk or a
        # part of it mounted, in any namespace, in a pool, or as swap.
        raise Problem("the disk is in use" if error.errno == errno.EBUSY else f"the disk does not open: {error.strerror}") from error
    try:
        yield Disk(fd, config, serial)
    finally:
        os.close(fd)


# ------------------------------------------------------------- format


def wipe(disk):
    """Zeroes the ends of the disk and of each old partition, where every file
    system, pool and partition table keeps its marks."""
    zeros = bytes(1 << 20)
    for start, end in disk.ranges():
        for begin in (start, max(start, end - EDGE)):
            at, stop = begin, min(begin + EDGE, end)
            while at < stop:
                at += os.pwrite(disk.fd, zeros[: stop - at], at)
    os.fsync(disk.fd)


def make_filesystem(disk, label, new_uuid):
    """Erases the disk and puts one ext4 on it, all through the exclusive handle."""
    # udev reads a disk's partitions again whenever somebody closed it after a
    # write, unless it is locked. That would take the new partition away.
    fcntl.flock(disk.fd, fcntl.LOCK_EX)
    step("erase the old file systems")
    wipe(disk)
    step("write the partition table")
    table = f'label: gpt\ntype=linux, name="{label}"\n'
    done = disk.tool("sfdisk", "--quiet", "--force", "--no-reread", "--no-tell-kernel", "--wipe", "never", disk.path, input=table)
    if done.returncode != 0:
        raise Problem("the partition table was not written")
    os.fsync(disk.fd)
    step("read the partition table")
    for attempt in range(20):
        try:
            fcntl.ioctl(disk.fd, BLKRRPART)
            break
        except OSError as error:
            if error.errno != errno.EBUSY or attempt == 19:
                raise Problem(f"the kernel did not take the partition table: {error.strerror}") from error
            time.sleep(0.5)
    step("open the partition")
    with disk.partition(os.O_RDWR) as part:
        # mkfs claims the partition for itself, and refuses when somebody else was
        # faster. Our open partition keeps the kernel from reading the table again.
        disk.share()
        fcntl.flock(disk.fd, fcntl.LOCK_EX)
        step("make the file system")
        # Few, large files: one inode a megabyte, and all tables written now, so
        # that nothing writes them later.
        done = part.tool("mkfs.ext4", "-q", "-F", "-U", new_uuid, "-L", label, "-m", "0", "-T", "largefile",
                         "-E", "lazy_itable_init=0,lazy_journal_init=0", part.path)
        if done.returncode != 0:
            raise Problem("the file system was not made")
        os.fsync(part.fd)
        if not disk.attached() or part.holds().get("UUID") != new_uuid:
            raise Problem("the new file system does not answer with its UUID")


# ------------------------------------------------------------- mount


def flush_for_real(disk):
    """Make Linux flush the disk's own cache.

    The USB bridge does not say whether the disk has a write cache, and Linux then
    takes it for none and never flushes. ext4's journal and borg's commits both
    need the flush when a disk drops off. "temporary" changes only what Linux
    believes, nothing on the disk.
    """
    for cache in disk.sys.resolve().glob("device/scsi_disk/*/cache_type"):
        if cache.read_text().strip() == "write through":
            cache.write_text("temporary write back")


def mount(part, folder):
    """mount(8) would turn the handle back into a name, so this asks the kernel."""
    libc = ctypes.CDLL(None, use_errno=True)
    nosuid, nodev, noexec, noatime = 2, 4, 8, 1024
    done = libc.mount(part.path.encode(), os.fsencode(folder), b"ext4", ctypes.c_ulong(nosuid | nodev | noexec | noatime),
                      b"errors=remount-ro")
    if done != 0:
        raise Problem(f"the disk does not mount: {os.strerror(ctypes.get_errno())}")


def unmount(folder):
    """Whether the disk took everything and let go."""
    for _ in range(10):
        if subprocess.run(["umount", str(folder)], capture_output=True, check=False).returncode == 0:
            return True
        time.sleep(1)
    subprocess.run(["umount", "-l", str(folder)], capture_output=True, check=False)
    return False


@contextlib.contextmanager
def mounted(config, serial, want, folder):
    """The disk's file system at a folder, in a mount namespace of our own."""
    with hold(config, serial) as disk, disk.partition() as part:
        there = part.holds()
        kind, found = there.get("TYPE"), there.get("UUID", "")
        if (kind, found) != ("ext4", want):
            raise Problem(f"the disk holds another file system ({kind or 'none'} {found}); nothing was written to it")
        os.unshare(os.CLONE_NEWNS)
        subprocess.run(["mount", "--make-rslave", "/"], check=True)
        flush_for_real(disk)
        # After a drop: replay the journal and repair what is safe to repair.
        step("check the file system")
        fsck = part.tool("e2fsck", "-p", part.path, capture_output=True)
        # 0 is clean, 1 is repaired. A check that was killed has a negative code.
        if fsck.returncode not in (0, 1):
            if disk.dropped():
                raise Problem("the disk dropped off while it was checked")
            raise Problem(f"the disk's file system is damaged or was not checked to the end (e2fsck says {fsck.returncode})")
        folder.mkdir(mode=0o700, exist_ok=True)
        step("mount the file system")
        mount(part, folder)
        try:
            if folder.stat().st_dev != part.rdev or filesystem_uuid(folder) != want:
                raise Problem("the disk's folder is not the disk")
            yield folder
        except (Problem, OSError) as error:
            unmount(folder)
            if disk.dropped():
                print(error, file=sys.stderr, flush=True)
                raise Problem("the disk dropped off while it was in use; look at its cable and port") from error
            raise
        except BaseException:
            unmount(folder)
            raise
        if not unmount(folder):
            raise Problem("the disk did not unmount cleanly, so its last writes are not sure")
