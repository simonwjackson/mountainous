#!/usr/bin/env python3
"""Lets identical files use the same blocks of a btrfs disk. The kernel does it (FIDEDUPERANGE): it holds both files, compares every byte, and
shares only what is the same. No file is replaced or written: contents, times, modes and owners stay, and a later change of one file leaves
the others alone. What is asked here is only a guess: the same size and the same last two names of the path.

  share.py --record FILE [--min-kib N] [--minutes N] [--all] [--dry-run] FOLDER...

Each run adds a line to the record. It looks only at groups with a file that came or changed since the last run that got to its end; --all,
and a first run, look at everything. What gives the most goes first, so what a limit leaves for the next night is the small part.
Ends with 0, or with 4 when a limit ended it: the time, the room (--unallocated-gib, --metadata-grows-mib), or the server that --ask names
(HOST:PORT) took longer than --slow seconds to answer, twice in a row. The limits are looked at during the walk and before each 16 MiB.
--not-beside LOCK: with 4 at once when another holds that lock file, else this holds it to its end. So the run that moves folders away
never meets a file that is open here. The kernel lets the lock go when this ends in any way.

Measured on Fuji, 2027-01-01, on 11 GB of worker folders with 341 333 entries: files from 128 KiB gave 3.5 GB in 12 minutes, those from 4 to
128 KiB another 0.9 GB in 5. The list of all sha256, sizes, modes, owners and times was the same after it. Below 4 KiB a file has no block
of its own to share. That disk has no I/O scheduler, so the idle class does nothing there: --rest is what spares the others."""
import argparse, collections, ctypes, fcntl, json, os, re, socket, stat, struct, subprocess, sys, time

FIDEDUPERANGE, FIEMAP = 0xC0189436, 0xC020660B
CHUNK = 16 << 20


def arguments():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("folders", nargs="+")
    a.add_argument("--record", required=True)
    a.add_argument("--min-kib", type=int, default=4)
    a.add_argument("--minutes", type=float, default=30)
    a.add_argument("--all", action="store_true")
    a.add_argument("--look-every", type=float, default=5, help="seconds between two looks at the limits")
    a.add_argument("--rest", type=float, default=0.5, help="seconds of rest for each second of work")
    a.add_argument("--unallocated-gib", type=float, default=6)
    a.add_argument("--metadata-grows-mib", type=float, default=500)
    a.add_argument("--ask", default="")
    a.add_argument("--slow", type=float, default=2)
    a.add_argument("--not-beside", default="", metavar="LOCK")
    a.add_argument("--dry-run", action="store_true")
    return a.parse_args()


class Limit(Exception):
    """Why this run ends before its work does."""


def extents(fd):
    """Where the file lies: [(logical, physical, length)], or None when a part has no blocks of its own (small files lie in the metadata)."""
    out, at = [], 0
    while True:
        buffer = bytearray(struct.pack("<QQIIII", at, 2**64 - 1 - at, 0, 0, 256, 0) + bytes(256 * 56))
        fcntl.ioctl(fd, FIEMAP, buffer, True)
        n = struct.unpack_from("<I", buffer, 20)[0]
        for i in range(n):
            logical, physical, length, _, _, flags = struct.unpack_from("<QQQQQI", buffer, 32 + i * 56)
            if flags & 0x206:  # inline, or not on the disk yet
                return None
            out.append((logical, physical, length))
            at = logical + length
            if flags & 1:
                return out
        if not n:
            return out


def share(source, target, size, before_part):
    """Yields the bytes of each part that is shared, and last whether all was the same. Both are opened for reading only."""
    done = 0
    while done < size:
        before_part()
        length = min(size - done, CHUNK)
        buffer = bytearray(struct.pack("<QQHHI", done, length, 1, 0, 0) + struct.pack("<qQQiI", target, done, 0, 0, 0))
        fcntl.ioctl(source, FIDEDUPERANGE, buffer, True)
        _, _, got, status, _ = struct.unpack_from("<qQQiI", buffer, 24)
        if status < 0:
            raise OSError(-status, os.strerror(-status))
        if status or not got:
            yield 0, False
            return
        done += got
        yield got, done >= size


def room(folder):
    said = subprocess.run(["btrfs", "filesystem", "usage", "-b", folder], capture_output=True, text=True).stdout
    unallocated = re.search(r"Device unallocated:\s+(\d+)", said)
    metadata = re.search(r"^Metadata,\w+: Size:\d+, Used:(\d+)", said, re.M)
    data = re.search(r"^Data,\w+: Size:\d+, Used:(\d+)", said, re.M)
    if not (unallocated and metadata and data):
        sys.exit("btrfs does not say how much room there is")
    return {"unallocated": int(unallocated[1]), "metadata": int(metadata[1]), "data": int(data[1])}


def answers(where):
    """Seconds until the server says something to a plain request."""
    host, port = where.rsplit(":", 1)
    begun = time.monotonic()
    try:
        with socket.create_connection((host, int(port)), timeout=10) as s:
            s.sendall(b"GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            s.recv(1)
    except OSError:
        return 99.0
    return time.monotonic() - begun


def groups(folders, least, since, before_part):
    found = collections.defaultdict(list)
    for folder in folders:
        device = os.lstat(folder).st_dev
        todo = [folder]
        while todo:
            before_part()
            try:
                entries = list(os.scandir(todo.pop()))
            except OSError:
                continue
            for e in entries:
                try:
                    s = e.stat(follow_symlinks=False)
                except OSError:
                    continue
                if s.st_dev != device:
                    continue
                if stat.S_ISDIR(s.st_mode):
                    todo.append(e.path)
                elif stat.S_ISREG(s.st_mode) and s.st_size >= least and s.st_uid == os.getuid():
                    found[(s.st_size, *e.path.split("/")[-2:])].append((s.st_ctime, s.st_ino, e.path))
    for key, files in found.items():
        files = sorted({f[1]: f for f in files}.values())  # one name of a hard link is enough
        if len(files) > 1 and files[-1][0] >= since:
            yield key[0], files


def last_whole(record):
    """When the last run began that got to its end; 0 when none did."""
    began = 0
    try:
        for line in open(record, errors="replace"):
            try:
                one = json.loads(line)
            except ValueError:
                continue  # a run that was cut off while it wrote
            if isinstance(one, dict) and one.get("end") == "all done" and not one.get("dry") and isinstance(one.get("began"), (int, float)):
                began = one["began"]
    except FileNotFoundError:
        pass
    return began


def main():
    a = arguments()
    if a.not_beside:
        os.makedirs(os.path.dirname(a.not_beside), exist_ok=True)
        lock = open(a.not_beside, "a")  # held until this process ends
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("another run works on these folders: not tonight")
            return 4
    since = 0 if a.all else last_whole(a.record)
    begun = time.monotonic()
    first = room(a.folders[0])
    log = {"began": time.time(), "since": since, "dry": a.dry_run, "files": 0, "shared_files": 0, "shared_bytes": 0, "already": 0, "differ": 0, "small": 0, "failed": 0, "slowest_answer": 0.0, "end": "all done"}
    state = {"look": time.monotonic(), "slow": 0, "worked": time.monotonic()}

    def limit():
        if time.monotonic() - begun > a.minutes * 60:
            return "the time is over"
        if time.monotonic() - state["look"] < a.look_every:
            return ""
        state["look"] = time.monotonic()
        now = room(a.folders[0])
        if now["unallocated"] < a.unallocated_gib * 2**30:
            return "little unallocated"
        if now["metadata"] - first["metadata"] > a.metadata_grows_mib * 2**20:
            return "the metadata grows"
        if a.ask:
            took = answers(a.ask)
            log["slowest_answer"] = max(log["slowest_answer"], round(took, 3))
            state["slow"] = state["slow"] + 1 if took > a.slow else 0
            if state["slow"] > 1:
                return "the server is slow"
        return ""

    def before_part():
        """Rests for what was worked since the last rest, then looks at the limits."""
        worked = time.monotonic() - state["worked"]
        if worked > 0.01:
            # Never past the end of the time.
            time.sleep(max(0, min(worked * a.rest, begun + a.minutes * 60 - time.monotonic())))
        why = limit()
        state["worked"] = time.monotonic()
        if why:
            raise Limit(why)

    def one_group(size, files):
        kinds = []  # of each different content one file: (fd, its extents)
        try:
            for _, _, path in files:
                before_part()
                try:
                    # A pipe may lie there by now: without O_NONBLOCK the open waits for a writer.
                    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NOATIME | os.O_NONBLOCK)
                except OSError:
                    log["failed"] += 1
                    continue
                keep = False
                try:
                    if not stat.S_ISREG(os.fstat(fd).st_mode):
                        log["failed"] += 1
                        continue
                    where = extents(fd)
                    if where is None:
                        log["small"] += 1
                    elif any(where == k[1] for k in kinds):
                        log["already"] += 1
                    elif not kinds:
                        keep = True
                    else:
                        log["files"] += 1
                        for k in kinds:
                            same = False
                            for got, same in share(k[0], fd, size, before_part):
                                log["shared_bytes"] += got
                            if same:
                                log["shared_files"] += 1
                                break
                        else:
                            log["differ"] += 1
                            keep = len(kinds) < 4
                    if keep:
                        kinds.append((fd, where))
                except OSError as error:
                    log["failed"] += 1
                    log["last_error"] = f"{error}"
                finally:
                    if not keep:
                        drop(fd)
        finally:
            for fd, _ in kinds:
                drop(fd)

    def drop(fd):
        try:
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        except OSError:
            pass  # a pipe has no pages
        os.close(fd)

    try:
        work = sorted(groups(a.folders, a.min_kib * 1024, since, before_part), key=lambda g: -g[0] * (len(g[1]) - 1))  # what gives the most goes first
        log["walk_s"] = round(time.monotonic() - begun, 1)
        log["candidates"] = sum(len(f) - 1 for _, f in work)
        log["candidate_bytes"] = sum(size * (len(f) - 1) for size, f in work)
        for size, files in [] if a.dry_run else work:
            one_group(size, files)
    except Limit as why:
        log["end"] = str(why)
    subprocess.run(["btrfs", "filesystem", "sync", a.folders[0]], capture_output=True)
    last = room(a.folders[0])
    log.update(seconds=round(time.monotonic() - begun, 1), before=first, after=last, read_bytes=int(re.search(r"^read_bytes: (\d+)", open("/proc/self/io").read(), re.M)[1]))
    with open(a.record, "a") as f:
        f.write(json.dumps(log) + "\n")
    print(json.dumps(log, indent=1))
    return 0 if log["end"] == "all done" else 4


if __name__ == "__main__":
    sys.exit(main())
