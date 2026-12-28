"""Keep room for the metadata of every btrfs, and fail when there is none.

Usage: btrfs-room.py [--repair] [--state FILE] [/sys/fs/btrfs]

Btrfs keeps data and metadata in chunks of their own. When every chunk is given
out, metadata can be full while `df` still shows many free GB. Then even a
delete fails, since it writes metadata too: a clean-up frees nothing (tried on
2026-12-26 with the clean-up of the Nix store; on 2026-12-27 Yakushi could write
nothing any more). `df` and Beszel's disk alert see nothing of it.

What is left: the free part of the metadata chunks without the kernel's own
reserve, and the chunks that can still be made. It fails below a tenth of what
the metadata takes now, or below one more reserve, whichever is more. Beszel
reports a failed unit where the machine has that alarm (modules/monitoring/beszel).

--repair: when the disk has no room for two more chunks of metadata, half-empty
data chunks are put together, the emptiest first and two at a time, until there
is room for three and that same tenth, or five minutes are over. The steps took
30 seconds on Yakushi; there is a rest after each. At most one repair an hour. It moves data and deletes none.
It cannot help where the data itself fills the disk.

No repair on ARM with a kernel that is not known to be mended (`may_balance`): there it only looks, and still fails when the
room is short. On 2026-12-27 a balance of this kind broke off on Fuji (6.18.53) and its disk was read-only from then on.

The launcher (forgerie-rs, crates/launch/src/disk.rs) reckons `left` in the same
way, takes no builds below 0.5 GiB and opens again above 1 GiB. With metadata
twice and chunks of 1 GiB, a repair is due from 2 GiB down, and ends above 3.
"""

import argparse
from collections import namedtuple
import os
from pathlib import Path
import re
import subprocess
import sys
import time

GB = 1e9
HOUR = 3600
LIMIT = 300
# Between two steps, for whoever else needs the disk: its scheduler may know no priorities (Fuji's has none).
REST = float(os.environ.get("BTRFS_ROOM_REST", 15))
# How full a chunk may be, in percent, that is moved: each step moves more data for the same room.
STEPS = (5, 10, 20, 30)

# Two btrfs faults in the code that a balance runs through let one processor see the writes of another in the wrong order; that
# matters on ARM: "fix memory barrier order in reloc_root_is_dead()" (mended in 6.18.61) and "fix barrier usage in
# btrfs_record_root_in_trans()" (6.18.68, 7.3.9 and 7.4). 7.0 to 7.2 have neither. For each series of kernels the first that has both. Add a series when that is known.
MENDED = {(6, 18): 68, (7, 3): 9, (7, 4): 0}

# In bytes. left: for metadata; least: what is fine; used and most: metadata in use, and what it could ever have;
# unused: of the disk, in no chunk; chunk: what one more chunk of metadata takes of it, all copies.
Room = namedtuple("Room", "left least used most unused chunk")


def number(path):
    return int(path.read_text())


def look(fs):
    """The room of one /sys/fs/btrfs/<uuid>."""
    parts = {}
    for kind in ("data", "metadata", "system", "mixed"):
        folder = fs / "allocation" / kind
        if folder.is_dir():
            parts[kind] = {n: number(folder / n) for n in ("bytes_used", "total_bytes", "disk_total", "chunk_size")}
    meta = parts.get("metadata") or parts["mixed"]
    reserve = number(fs / "allocation" / "global_rsv_size")
    size = sum(number(d / "size") * 512 for d in (fs / "devices").iterdir())
    unused = max(0, size - sum(p["disk_total"] for p in parts.values()))
    # Metadata is there twice on most disks: each new byte takes that many.
    copies = meta["disk_total"] / meta["total_bytes"]
    used = meta["bytes_used"]
    most = meta["total_bytes"] - reserve + unused / copies
    return Room(most - used, max(reserve, used / 10), used, most, unused, meta["chunk_size"] * copies)


def names(fs):
    return sorted(d.name for d in (fs / "devices").iterdir())


def all_btrfs(root):
    return sorted(p for p in Path(root).glob("*-*-*-*-*") if (p / "allocation").is_dir())


def mounts(file="/proc/self/mountinfo"):
    """[(mount point, name of its device)] of every btrfs."""
    found = []
    for line in Path(file).read_text().splitlines():
        before, after = line.split(" - ", 1)
        kind, source = after.split()[:2]
        if kind == "btrfs":
            target = before.split()[4].encode().decode("unicode_escape")
            found.append((target, os.path.basename(os.path.realpath(source))))
    return found


def of(path, root="/sys/fs/btrfs"):
    """The /sys/fs/btrfs/<uuid> that holds this path, or None when it is on another file system."""
    path = os.path.realpath(path)
    while not os.path.ismount(path):
        path = os.path.dirname(path)
    device = dict(mounts()).get(path)
    return next((fs for fs in all_btrfs(root) if device in names(fs)), None)


def say(text):
    print(text, flush=True)


def told(room):
    return (
        f"{room.unused / GB:.1f} GB of the disk in no chunk, {room.used / GB:.1f} GB metadata in use, "
        f"room for {room.left / GB:.1f} GB more"
    )


def may_balance(kernel):
    """Whether a balance is safe on "<machine> <release>", as the running kernel says it."""
    machine, release = kernel.split(" ", 1)
    if not machine.startswith(("aarch64", "arm")):
        return True
    found = re.match(r"(\d+)\.(\d+)(?:\.(\d+))?", release)
    if not found:
        return False
    series, patch = (int(found[1]), int(found[2])), int(found[3] or 0)
    return series in MENDED and patch >= MENDED[series]


def repair(fs, where, target):
    room, until = look(fs), time.monotonic() + LIMIT
    # `least` is metadata; on the disk it takes all copies.
    goal = 3 * room.chunk + room.least * room.chunk / number(fs / "allocation" / "metadata" / "chunk_size")
    say(f"{where}: repair begins: {told(room)}; wanted: {goal / GB:.1f} GB in no chunk")
    for full in STEPS:
        while room.unused < goal and time.monotonic() < until:
            command = ["btrfs", "balance", "start", f"-dusage={full},limit=2", target]
            done = subprocess.run(command, capture_output=True, text=True)
            words = (done.stdout + done.stderr).strip().splitlines()
            before, room = room, look(fs)
            say(f"{where}: chunks up to {full} % full: {words[-1] if words else done.returncode}; {told(room)}")
            if done.returncode != 0:
                return
            if room.unused <= before.unused:
                break
            if room.unused < goal:
                time.sleep(REST)


def main():
    args = argparse.ArgumentParser()
    args.add_argument("root", nargs="?", default="/sys/fs/btrfs")
    args.add_argument("--repair", action="store_true")
    args.add_argument("--state", type=Path, help="remembers when the last repair was")
    args.add_argument("--mountinfo", default="/proc/self/mountinfo", help="for tests")
    args = args.parse_args()

    short = False
    for fs in all_btrfs(args.root):
        room, where = look(fs), ", ".join(names(fs))
        if args.repair and room.unused < 2 * room.chunk and (fs / "allocation" / "metadata").is_dir():
            target = next((t for t, device in mounts(args.mountinfo) if device in names(fs)), None)
            stamp = args.state / fs.name if args.state else None
            # The timer comes every ten minutes, give or take a minute.
            lately = stamp and stamp.exists() and time.time() - stamp.stat().st_mtime < HOUR - 120
            kernel = os.environ.get("BTRFS_ROOM_KERNEL") or " ".join((os.uname().machine, os.uname().release))
            if not may_balance(kernel):
                say(f"{where}: no repair: a balance is not safe on {kernel}, see MENDED in btrfs-room.py")
            elif target and not lately:
                if stamp:
                    stamp.touch()
                repair(fs, where, target)
                room = look(fs)
        say(f"{where}: room for {room.left / GB:.1f} GB more metadata, fine above {room.least / GB:.1f}")
        if room.left < room.least:
            short = True
            say(
                f"{where} is almost out of room for metadata; then nothing can be written or deleted, "
                "whatever df says. Putting data chunks together did not help or was not tried: "
                "`btrfs filesystem usage <mount point>`, and delete what has many small files."
            )
    return 1 if short else 0


if __name__ == "__main__":
    sys.exit(main())
