"""Make room on the disk by taking old garbage out of the Nix store.

Usage: store-room.py --floor-gib N [--generations 14d] [--state FILE] [--dry-run]
       store-room.py --copies [--state FILE] [--dry-run]

It looks every few minutes (store-room.timer) and does nothing while the disk
has room. All its values come from the disk and from what it measured there:

    floor  what others on this disk count on: a tenth of it, or --floor-gib
    young  floor + what comes in the busiest hour of a usual day
                                                       below: today's garbage too
    low    floor + the most that came in one hour      below: make room
    high   low + the most that came in one day         until: this much is free

Each look writes them to marks.json beside its record, for everybody to read: who
else cleans on this disk begins above `low`. All in bytes, `at` in seconds:

    {"at": 1798334400, "size": …, "free": …, "floor": …, "young": …, "low": …, "high": …}

Growth is what the Nix store added in the last 14 days: of an hour or a day the
smaller of what came onto the disk and what came into the store. What somebody else puts on the
disk is no measure for the store. On 2026-12-28 chats and code moved to Fuji, 64 GB
within an hour, and `low` stood at 84 of 184 GB for a day: every look took all of
today's garbage, and every command made it again. Until a day is on record, a
twentieth and a tenth of the disk stand in for it.

Dev shells stay warm: what `nix develop` made in the last week has a root in
/nix/var/nix/gcroots/dev-shells. Nix does not say when a path was last used, so
the week counts from the day the shell was made. After it, a shell that is still
in daily use goes only when room is short, and comes back with its next use.

Only garbage goes, the oldest first. A path is as young as the youngest path
that needs it. Garbage of the last day goes last, since somebody works with it:
only below `young`, and until a second such hour fits. What was taken and is back
within a day stays, unless less than the floor is free: at the floor others begin
to give way. Nix's own --max-freed takes paths in the order of the folder, so
today's tools before last month's.

A mark can lie higher than garbage reaches. When nothing old is left and less than
`low` is free, the next looks do nothing for six hours, or until `young`
(rest.json). A run ends after --minutes, and the next one goes on.

While Nix deletes it holds a lock, and a command that adds a path has to be answered
by the one that deletes. So this must never starve: it has a low weight, not an idle
one (background-slices.nix), a full one from --urgent on when less than `young` is
free, and it spares others by a pause after each batch, as long as the batch took.
Then nobody holds the lock.

Btrfs can run out of room for its metadata while many GB are free: files count
there, not bytes. So metadata has marks of its own, made in the same way: floor
is what the watch calls fine (btrfs-room.py, --btrfs-room), low and high add the
most that came in one hour and one day.

Source copies go first. `nix develop`, `nix build` and the like copy a project's
folder into the store whenever it has changed, and need it only to read the
flake: on 2026-12-27 they were 8.6 of the 10.4 million files in Yakushi's store.
They are called `source`, as the inputs of a flake and many downloads are. A
download has a deriver or a signature. An input has its hash in some flake.lock,
and those locks lie in the copies: so their hashes are written to locks.json
before anything goes, and count for 14 days after the last copy that had them.
When room is short, copies older than a day go before all other garbage, and the
younger ones before all other young garbage. --copies takes only
those older than a day, without need, in one call. It is for use by hand.

When that is not enough for `young`, dev shells lose their roots, the oldest first
and one at a time: ours, and those that other tools made (`nix develop
--profile`, direnv). A shell that a process was started in keeps its root. An
idle one that was loaded into a running shell, as direnv does, is not seen: it
loses its tools and fetches them at the next use. No other root is ever touched:
not systems, not packages.
"""

import argparse
import base64
import importlib.util
import json
import os
import re
from pathlib import Path
import sqlite3
import statistics
import subprocess
import sys
import time

GIB = 1024**3
HOUR, DAY = 3600, 86400
KEEP_RECORD = 14 * DAY
KEEP_SHELL = 7 * DAY
KEEP_LOCKS = 14 * DAY
REST = 6 * HOUR
PAUSE = 60
# Of a hash, so many letters are enough to tell it from the others.
CUT = 16
SHELLS = Path("/nix/var/nix/gcroots/dev-shells")
OTHERS = Path("/nix/var/nix/gcroots/auto")
DATABASE = "file:/nix/var/nix/db/db.sqlite?mode=ro"
BATCH_PATHS, BATCH_BYTES = 2000, 2 * GIB
# Where files count and not bytes, no size says how much a path gives back: look again after so many. Not after each few, since
# every call that deletes reads the whole of /nix/store/.links: 5 s on Yakushi with its names cached, 2 to 6 minutes on Aka.
FEW_PATHS = 200


def steps(record):
    """What came between two looks: (time, bytes on the disk, bytes in the store, bytes of metadata). `record`: [time, used, metadata
    in use or None, size of the store unpacked], in order. A step without the store's size, as all had until 2026-12-29, tells nothing."""
    more = lambda before, now: max(0, now - before) if None not in (before, now) else 0
    return [
        (now[0], more(before[1], now[1]), more(before[3], now[3]), more(before[2], now[2]))
        for before, now in zip(record, record[1:])
        if len(before) == len(now) == 4
    ]


def stored(disk, store, _):
    """What the store added to the disk. Taken of the sums and not of each step: a build fills its folder first, and that goes in the
    step in which the output comes into the store."""
    return min(disk, store)


def stored_metadata(disk, store, metadata):
    """The store's share of the metadata that came."""
    return metadata * min(1, store / disk) if disk else metadata * (store > 0)


def growth(added, window, of):
    """The most that was added within `window` seconds. `added`: steps(), `of`: stored or stored_metadata."""
    most, start, sums = 0, 0, [0, 0, 0]
    for at, *more in added:
        sums = [a + b for a, b in zip(sums, more)]
        while added[start][0] <= at - window:
            sums = [a - b for a, b in zip(sums, added[start][1:])]
            start += 1
        most = max(most, of(*sums))
    return most


def usual(added, of):
    """The busiest hour of a usual day: one day that filled the disk does not count."""
    days = {}
    for step in added:
        days.setdefault(int((added[-1][0] - step[0]) // DAY), []).append(step)
    # The day at either end can be a short one.
    whole = [day for day in days.values() if day[-1][0] - day[0][0] >= DAY / 2]
    return statistics.median_low([growth(day, HOUR, of) for day in whole or days.values()])


def known(added):
    return bool(added) and added[-1][0] - added[0][0] >= DAY - HOUR


def marks(size, floor, added):
    """floor, young, low and high in bytes."""
    floor = max(floor, size // 10)
    # A quiet week is no promise for the next hour.
    hour = max(usual(added, stored), size // 40) if known(added) else size // 20
    most = max(hour, growth(added, HOUR, stored)) if known(added) else hour
    day = growth(added, DAY, stored) if known(added) else size // 10
    low = floor + most
    # Never aim at more than half of the disk.
    return floor, floor + hour, low, max(low, min(low + day, size // 2))


def metadata_marks(room, added):
    """young, low and high for the room that btrfs has for metadata."""
    hour = usual(added, stored_metadata) if known(added) else room.least
    low = room.least + (max(hour, growth(added, HOUR, stored_metadata)) if known(added) else room.least)
    high = low + (growth(added, DAY, stored_metadata) if known(added) else room.least)
    # Never aim at more than half of what there can be.
    return room.least + hour, low, max(low, min(high, room.most / 2))


def ages(dead, registered, referrers):
    """The time of the youngest path that needs each dead path, itself included."""
    age = {}
    for first in dead:
        stack = [(first, False)]
        while stack:
            path, done = stack.pop()
            if done:
                needs = (age.get(r, 0) for r in referrers.get(path, ()))
                age[path] = max([registered.get(path, 0), *needs])
            elif path not in age:
                age[path] = registered.get(path, 0)
                stack.append((path, True))
                stack.extend((r, False) for r in referrers.get(path, ()) if r not in age)
    return age


def batches(order, age, sizes, missing, most=BATCH_PATHS):
    """Cuts the list after what is still `missing()`, and only where the age changes: what needs a path goes with it.

    `missing()` is None where bytes are not short: then only the number of paths counts."""
    batch, total = [], 0
    for i, path in enumerate(order):
        batch.append(path)
        total += sizes.get(path, 0)
        short = missing()
        full = len(batch) >= most or (short is not None and total >= min(short, BATCH_BYTES))
        if i + 1 == len(order) or (full and age[order[i + 1]] != age[path]):
            yield batch
            batch, total = [], 0


def database(dead):
    dead = set(dead)
    registered, sizes, referrers, names = {}, {}, {}, {}
    with sqlite3.connect(DATABASE, uri=True) as db:
        for number, path, at, size in db.execute(
            "select id, path, registrationTime, narSize from ValidPaths"
        ):
            if path in dead:
                names[number], registered[path], sizes[path] = path, at, size or 0
        for referrer, reference in db.execute("select referrer, reference from Refs"):
            if referrer != reference and referrer in names and reference in names:
                referrers.setdefault(names[reference], []).append(names[referrer])
        # Nix keeps a .drv as long as an output that it made is there.
        for drv, output in db.execute(
            "select o.drv, v.id from DerivationOutputs o join ValidPaths v on v.path = o.path "
            "join ValidPaths d on d.id = o.drv and d.path = v.deriver"
        ):
            if drv in names and output in names:
                referrers.setdefault(names[drv], []).append(names[output])
    for path in dead - registered.keys():
        # Left over from a build that broke off: no entry, only files.
        try:
            registered[path] = os.lstat(path).st_ctime
        except OSError:
            registered[path] = 0
    return registered, sizes, referrers


def locks_of(source):
    """The hashes of the inputs that the flake.lock files of a folder name, as the database writes them, cut short."""
    found = set()
    top = source.rstrip("/").count("/")
    for folder, below, files in os.walk(source):
        # Deeper ones are other people's: tests and packages that came along.
        below[:] = [] if folder.count("/") - top >= 3 else [b for b in below if b not in ("node_modules", ".git", "target")]
        if "flake.lock" in files:
            try:
                nodes = json.loads(Path(folder, "flake.lock").read_text())["nodes"].values()
                hashes = [node.get("locked", {}).get("narHash", "") for node in nodes]
                found.update(base64.b64decode(h[7:]).hex()[:CUT] for h in hashes if h.startswith("sha256-"))
            except (OSError, ValueError, KeyError, TypeError, AttributeError):
                pass
    return sorted(found)


def locked(now, state, dry_run):
    """The hashes of all inputs that a lock in the store names, or named within the last 14 days. Kept in `state`."""
    try:
        known = json.loads(state.read_text())
        known = {path: (float(at), list(hashes)) for path, (at, hashes) in known.items()}
    except (OSError, ValueError, TypeError, AttributeError):
        known = {}
    with sqlite3.connect(DATABASE, uri=True) as db:
        sources = [p for (p,) in db.execute("select path from ValidPaths where path like '%-source'")]
    # A path in the store never changes: each is read once.
    for path in sources:
        known[path] = now, known[path][1] if path in known else locks_of(path)
    known = {path: (at, hashes) for path, (at, hashes) in known.items() if now - at < KEEP_LOCKS}
    hashes = {h for _, named in known.values() for h in named}
    if dry_run:
        return hashes
    state.parent.mkdir(parents=True, exist_ok=True)
    new = state.with_suffix(".new")
    with open(new, "w") as file:
        json.dump(known, file)
        file.flush()
        os.fsync(file.fileno())
    new.replace(state)
    return hashes


def store_size():
    """The size of all paths, unpacked. None when the database does not say."""
    try:
        with sqlite3.connect(DATABASE, uri=True) as db:
            return db.execute("select sum(narSize) from ValidPaths").fetchone()[0]
    except sqlite3.Error:
        return None


def held_back(young, referrers, taken):
    """Those of the young that were taken within a day and are back, and what they need."""
    needs = {}
    for path, by in referrers.items():
        for r in by:
            needs.setdefault(r, []).append(path)
    stack, found = [p for p in young if p in taken], set()
    while stack:
        path = stack.pop()
        if path not in found:
            found.add(path)
            stack.extend(needs.get(path, ()))
    return found


def source_copies(dead, referrers, inputs):
    """Those of the dead paths that are a copy of somebody's folder, and that nothing needs."""
    with sqlite3.connect(DATABASE, uri=True) as db:
        sources = db.execute(
            "select path, hash from ValidPaths where path like '%-source' and ca like 'fixed:r:sha256:%' "
            "and coalesce(deriver, '') = '' and coalesce(sigs, '') = ''"
        ).fetchall()
    return {p for p, hashed in sources if p in dead and hashed[7:][:CUT] not in inputs and not referrers.get(p)}


def root_shells(now):
    """Gives each dev shell of the last week a root, and takes back the older ones."""
    with sqlite3.connect(DATABASE, uri=True) as db:
        made = db.execute(
            "select path from ValidPaths where path like '%-env' and registrationTime > ?",
            (now - KEEP_SHELL,),
        ).fetchall()
    # `nix develop` writes a file. A folder of that name is a python or perl with its packages.
    young = {os.path.basename(path): path for (path,) in made if os.path.isfile(path)}
    SHELLS.mkdir(exist_ok=True)
    for link in SHELLS.iterdir():
        if link.name not in young:
            link.unlink()
    for name, path in young.items():
        if not (SHELLS / name).is_symlink():
            (SHELLS / name).symlink_to(path)
    return len(young)


def rooted_shells():
    """Every dev shell that has a root: its file, when it was made or linked last, and its roots."""
    shells = {}
    with sqlite3.connect(DATABASE, uri=True) as db:
        made = dict(db.execute("select path, registrationTime from ValidPaths where path like '%-env'"))
    for root in [*SHELLS.iterdir(), *OTHERS.iterdir()]:
        try:
            link = Path(os.readlink(root)) if root.parent == OTHERS else root
            env = link.resolve(strict=True)
            # What `nix develop` makes is a file. A folder of that name is a package.
            if env.parent != Path("/nix/store") or not env.name.endswith("-env") or not env.is_file():
                continue
            at = max(link.lstat().st_mtime if root.parent == OTHERS else 0, made.get(str(env), 0))
        except (OSError, RuntimeError):
            continue
        last, roots = shells.get(env, (0, []))
        shells[env] = max(last, at), [*roots, root]
    return sorted((at, env, roots) for env, (at, roots) in shells.items())


def in_use(env):
    """Whether a process was started in this shell: its PATH then has the shell's own in it."""
    try:
        path = json.loads(env.read_text())["variables"]["PATH"]["value"].encode()
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        # Not a shell that we understand. Leave it.
        return True
    for process in Path("/proc").glob("[0-9]*/environ"):
        try:
            if path and path in process.read_bytes():
                return True
        except OSError:
            pass
    return False


def garbage(now, locks, dry_run=False):
    """Dead paths older than a day and younger ones, each with the source copies first and then the oldest; age and size."""
    dead = nix("nix-store", "--gc", "--print-dead").stdout.split()
    registered, sizes, referrers = database(dead)
    age = ages(dead, registered, referrers)
    try:
        copies = source_copies(set(dead), referrers, locked(now, locks, dry_run))
    except OSError as error:
        # Without the hashes nobody can tell. Then they are garbage like any other.
        print(f"source copies are not told apart: {error}", flush=True)
        copies = set()
    order = sorted(dead, key=lambda p: (p not in copies, age[p]))
    old = [p for p in order if age[p] < now - DAY]
    young = [p for p in order if age[p] >= now - DAY]
    return old, young, age, sizes, copies, referrers


def metadata_of(args):
    """A function that tells the room for metadata now, or None where the store is on no btrfs."""
    if not args.btrfs_room:
        return None
    spec = importlib.util.spec_from_file_location("btrfs_room", args.btrfs_room)
    btrfs = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(btrfs)
    fs = Path(args.sys, args.fs) if args.fs else btrfs.of("/nix/store", args.sys)
    return (lambda: btrfs.look(fs)) if fs else None


# On a full disk Nix cannot open its database unless it gives up its reserve.
RESERVE = Path("/nix/var/nix/db/reserved")
FULL = []


def nix(command, *args):
    return subprocess.run([command, *FULL, *args], capture_output=True, text=True)


def delete(batch):
    """Deletes what nobody uses, and then what only .links still has of it."""
    if not delete_unused(batch):
        # A call that stops at a held path does not get to .links, so the blocks of what it deleted are still taken. One that
        # deletes nothing does.
        nix("nix-store", "--delete")


def delete_unused(batch):
    """Nix stops at the first path that somebody uses, and names it: that one stays. Whether the last call ended well."""
    ended = False
    while batch:
        result = nix("nix-store", "--delete", *batch)
        ended = result.returncode == 0
        if ended:
            break
        named = [p for p in re.findall(r"/nix/store/[^\s'\"]+", result.stderr) if p in batch]
        batch = [p for p in batch if p not in named and os.path.lexists(p)]
        if not named:
            if len(batch) < 2:
                break
            # It says something else. By halves, so that one bad path spoils nothing.
            middle = len(batch) // 2
            ended = delete_unused(batch[:middle])
            batch = batch[middle:]
    return ended


def only_copies(locks, dry_run):
    """Takes the source copies older than a day, the oldest first, in one call."""
    begin = time.monotonic()
    old, _, age, _, copies, _ = garbage(time.time(), locks, dry_run)
    old = [p for p in old if p in copies]
    print(f"{len(old)} source copies older than a day that nobody holds", flush=True)
    if old and not dry_run:
        # The rest goes the next day.
        batch = old[:BATCH_PATHS]
        delete(batch)
        gone = sum(not os.path.lexists(p) for p in batch)
        print(f"{gone} deleted in {time.monotonic() - begin:.0f} s", flush=True)
    return 0


def arguments():
    args = argparse.ArgumentParser()
    args.add_argument("--floor-gib", type=int, default=0)
    args.add_argument("--old-start-bytes", type=int, help="start old garbage collection below this much free space")
    args.add_argument("--young-start-bytes", type=int, help="never collect young garbage at or above this much free space")
    args.add_argument("--generations", help="system generations older than this go too, when room is short")
    args.add_argument("--state", type=Path, default=Path("/var/lib/store-room/record.json"))
    args.add_argument("--dry-run", action="store_true")
    args.add_argument("--minutes", type=float, default=20, help="end after so many; the next run goes on")
    args.add_argument("--copies", action="store_true", help="only source copies older than a day, without need")
    args.add_argument("--btrfs-room", type=Path, help="btrfs-room.py, which knows the room for metadata")
    args.add_argument("--repair", help="a command that makes room for metadata without deleting anything")
    args.add_argument("--urgent", help="a command that gives this more of the machine; asked when less than `young` is free")
    args.add_argument("--sys", default="/sys/fs/btrfs", help="for tests: where the kernel tells of btrfs")
    args.add_argument("--fs", help="for tests: the name of the folder in --sys")
    args.add_argument("--disk", help="for tests: a command that prints the size and the free bytes")
    return args.parse_args()


def kept(path, empty):
    """What an earlier run wrote there."""
    try:
        return type(empty)(json.loads(path.read_text()))
    except (OSError, ValueError, TypeError):
        return empty


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    new = path.with_suffix(".new")
    new.write_text(json.dumps(value))
    new.chmod(0o644)
    new.replace(path)


def attempt(what):
    try:
        return what()
    except OSError as error:
        print(f"goes on without: {error}", flush=True)


def room_on(command):
    """The size of the store's disk and what is free on it."""
    if command:
        return tuple(map(int, subprocess.check_output(command, shell=True, text=True).split()))
    os.sync()
    disk = os.statvfs("/nix/store")
    return disk.f_blocks * disk.f_frsize, disk.f_bavail * disk.f_frsize


def main():
    args = arguments()
    say = lambda text: print(text, flush=True)
    beside = args.state.with_name
    locks = beside("locks.json")
    if args.copies:
        return only_copies(locks, args.dry_run)

    metadata = metadata_of(args)

    look = lambda: room_on(args.disk)
    begin, now = time.monotonic(), time.time()
    size, free = look()

    record = [r for r in kept(args.state, []) if now - KEEP_RECORD < r[0] <= now]
    taken = {path: at for path, at in kept(beside("taken.json"), {}).items() if now - DAY < at <= now}

    def note(at, free):
        record.append([at, size - free, metadata().used if metadata else None, store_size()])
        if record[-1][3] is None:
            record[-1].pop()
        args.dry_run or write(args.state, record)

    def tell():
        said = {"at": int(time.time()), "size": size, "free": free, "floor": floor, "young": young_low, "low": low, "high": high}
        args.dry_run or write(beside("marks.json"), said)

    if free < GIB // 16:
        FULL.extend(["--option", "gc-reserved-space", "0"])
        RESERVE.unlink(missing_ok=True)
        os.sync()

    attempt(lambda: note(now, free))
    added = steps(record)
    floor, young_low, low, high = marks(size, args.floor_gib * GIB, added)
    if args.old_start_bytes is not None:
        low = high = args.old_start_bytes
    if args.young_start_bytes is not None:
        young_low = args.young_start_bytes
    say(f"{free / GIB:.1f} GiB free; floor {floor / GIB:.1f}, young {young_low / GIB:.1f}, low {low / GIB:.1f}, high {high / GIB:.1f}")
    attempt(tell)
    meta_young = meta_low = meta_high = 0
    if metadata:
        meta_young, meta_low, meta_high = metadata_marks(metadata(), added)
        say(
            f"metadata: room for {metadata().left / GIB:.1f} GiB; young {meta_young / GIB:.1f}, "
            f"low {meta_low / GIB:.1f}, high {meta_high / GIB:.1f}"
        )

    def has(goal, meta_goal):
        return free >= goal and (not metadata or metadata().left >= meta_goal)

    def keep_young():
        if args.young_start_bytes is not None:
            return free >= young_low
        return has(young_low, meta_young)

    # Each has a goal of its own: only what was short at the start is brought to `high`.
    scarce = free < low
    meta_scarce = metadata is not None and metadata().left < meta_low
    late = lambda: time.monotonic() - begin > args.minutes * 60

    if not args.dry_run:
        say(f"{attempt(lambda: root_shells(now))} dev shells of the last week keep a root")
    if has(low, meta_low):
        return 0
    until = kept(beside("rest.json"), {}).get("until", 0)
    if now < until <= now + REST and has(young_low, meta_young) and not args.dry_run:
        say(f"nothing old was left at the last look; the next one is in {(until - now) / 60:.0f} minutes, or below `young`")
        return 0
    if meta_scarce and args.repair and not args.dry_run:
        # It deletes nothing, so it goes before anything that does.
        done = subprocess.run(args.repair, shell=True, capture_output=True, text=True)
        say(f"asked for a repair of the metadata ({done.returncode}): room for {metadata().left / GIB:.1f} GiB now")
        if has(low, meta_low):
            return 0

    def press():
        if args.urgent and not args.dry_run and not has(young_low, meta_young):
            subprocess.run(args.urgent, shell=True)

    press()
    if args.generations and not args.dry_run:
        nix("nix-env", "-p", "/nix/var/nix/profiles/system", "--delete-generations", args.generations)

    pause = 0

    def take(paths, age, sizes, goal, meta_goal, is_young=False):
        nonlocal free, pause
        missing = lambda: goal - free if goal > free else None
        for batch in batches(paths, age, sizes, missing, FEW_PATHS if meta_scarce else BATCH_PATHS):
            if late() or has(goal, meta_goal) or (is_young and args.young_start_bytes is not None and keep_young()):
                break
            time.sleep(pause)
            started = time.monotonic()
            delete(batch)
            if is_young:
                taken.update((p, time.time()) for p in batch if not os.path.lexists(p))
                attempt(lambda: write(beside("taken.json"), taken))
            free = look()[1]
            press()  # others fill the disk meanwhile
            pause = min(PAUSE, time.monotonic() - started) if has(young_low, meta_young) else 0

    def clean():
        old, young, age, sizes, copies, referrers = garbage(now, locks, args.dry_run)
        total = lambda paths: sum(sizes.get(p, 0) for p in paths) / GIB
        say(
            f"garbage: {len(old)} paths older than a day ({total(old):.1f} GiB unpacked), "
            f"{len(young)} younger ({total(young):.1f}); {len(copies)} of them source copies"
        )
        if args.dry_run:
            return
        apart = lambda paths: ([p for p in paths if p in copies], [p for p in paths if p not in copies])
        for paths in apart(old):
            take(paths, age, sizes, high if scarce else low, meta_high if meta_scarce else meta_low)
        if keep_young():
            return
        # Room for a second such hour, or the next one is back at once.
        goal = min(high, 2 * young_low - floor) if free < young_low else young_low
        back = held_back(young, referrers, taken)
        for paths in apart([p for p in young if p not in back]):
            take(paths, age, sizes, goal, meta_young, True)
        if back and free < floor:
            say(f"below the floor: {len(back)} that were taken today and are back go again")
            for paths in apart([p for p in young if p in back]):
                take(paths, age, sizes, floor, 0, True)
        elif back:
            say(f"{len(back)} were taken today and are back: they stay")

    clean()
    for at, env, roots in rooted_shells():
        if late() or keep_young():
            break
        used = in_use(env)
        say(
            f"dev shell {env.name}, {(now - at) / DAY:.1f} days old, {len(roots)} roots: "
            + ("in use, stays" if used else "gives way")
        )
        if used or args.dry_run:
            continue
        for root in roots:
            root.unlink(missing_ok=True)
        clean()
    if args.dry_run:
        return 0
    attempt(lambda: note(time.time(), free))
    attempt(tell)
    say(f"now {free / GIB:.1f} GiB free")
    if late():
        say(f"{args.minutes:.0f} minutes are over; the next run goes on")
    elif not has(low, meta_low):
        attempt(lambda: write(beside("rest.json"), {"until": time.time() + REST}))
    if free < floor:
        # It fails also when only the time was too short: the snapshots go by now, and somebody has to know.
        say("less than the floor is free" if late() else "the store has nothing more to give: something else fills this disk")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
