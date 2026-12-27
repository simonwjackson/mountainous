"""Make room on the disk by taking old garbage out of the Nix store.

Usage: store-room.py --floor-gib N [--generations 14d] [--state FILE] [--dry-run]

It looks every few minutes (store-room.timer) and does nothing while the disk
has room. All its values come from the disk and from what it measured there:

    floor  what others on this disk count on: a tenth of it, or --floor-gib
    low    floor + the most that came in one hour      below: make room
    high   low + the most that came in one day         until: this much is free

Each look writes them to marks.json beside its record, for everybody to read: who
else cleans on this disk begins above `low`. All in bytes, `at` in seconds:

    {"at": 1798334400, "size": …, "free": …, "floor": …, "low": …, "high": …}

Growth is what was added in the last 14 days, whoever added it. Until a day is
on record, a twentieth and a tenth of the disk stand in for it.

Dev shells stay warm: what `nix develop` made in the last week has a root in
/nix/var/nix/gcroots/dev-shells. Nix does not say when a path was last used, so
the week counts from the day the shell was made. After it, a shell that is still
in daily use goes only when room is short, and comes back with its next use.

Only garbage goes, the oldest first. A path is as young as the youngest path
that needs it. Garbage of the last day goes last, since somebody works with it,
and only until `low` is free again: at the floor others begin to give way. Nix's
own --max-freed takes paths in the order of the folder, so today's tools before
last month's.

When that is not enough for `low`, dev shells lose their roots, the oldest first
and one at a time: ours, and those that other tools made (`nix develop
--profile`, direnv). A shell that a process was started in keeps its root. An
idle one that was loaded into a running shell, as direnv does, is not seen: it
loses its tools and fetches them at the next use. No other root is ever touched:
not systems, not packages.
"""

import argparse
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import time

GIB = 1024**3
HOUR, DAY = 3600, 86400
KEEP_RECORD = 14 * DAY
KEEP_SHELL = 7 * DAY
SHELLS = Path("/nix/var/nix/gcroots/dev-shells")
OTHERS = Path("/nix/var/nix/gcroots/auto")
DATABASE = "file:/nix/var/nix/db/db.sqlite?mode=ro"
BATCH_PATHS, BATCH_BYTES = 2000, 2 * GIB


def growth(record, window):
    """The most that was added within `window` seconds. `record`: [time, used bytes], in order."""
    added = [
        (now[0], max(0, now[1] - before[1]))
        for before, now in zip(record, record[1:])
    ]
    most = total = start = 0
    for at, more in added:
        total += more
        while added[start][0] <= at - window:
            total -= added[start][1]
            start += 1
        most = max(most, total)
    return most


def marks(size, floor, record):
    floor = max(floor, size // 10)
    known = record and record[-1][0] - record[0][0] >= DAY
    hour = growth(record, HOUR) if known else size // 20
    day = growth(record, DAY) if known else size // 10
    low = floor + hour
    # Never aim at more than half of the disk.
    return floor, low, max(low, min(low + day, size // 2))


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


def batches(order, age, sizes, missing):
    """Cuts the list after what is still `missing()`, and only where the age changes: what needs a path goes with it."""
    batch, total = [], 0
    for i, path in enumerate(order):
        batch.append(path)
        total += sizes.get(path, 0)
        full = len(batch) >= BATCH_PATHS or total >= min(missing(), BATCH_BYTES)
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


def garbage(now):
    """Dead paths older than a day and younger ones, each the oldest first, with age and size."""
    dead = nix("nix-store", "--gc", "--print-dead").stdout.split()
    registered, sizes, referrers = database(dead)
    age = ages(dead, registered, referrers)
    order = sorted(dead, key=lambda p: age[p])
    old = [p for p in order if age[p] < now - DAY]
    return old, order[len(old):], age, sizes


# On a full disk Nix cannot open its database unless it gives up its reserve.
RESERVE = Path("/nix/var/nix/db/reserved")
FULL = []


def nix(command, *args):
    return subprocess.run([command, *FULL, *args], capture_output=True, text=True)


def delete(batch):
    result = nix("nix-store", "--delete", *batch)
    if result.returncode == 0:
        return
    if len(batch) == 1:
        # Somebody uses it since we looked. It stays.
        return
    middle = len(batch) // 2
    delete(batch[:middle])
    delete(batch[middle:])


def main():
    args = argparse.ArgumentParser()
    args.add_argument("--floor-gib", type=int, default=0)
    args.add_argument("--generations", help="system generations older than this go too, when room is short")
    args.add_argument("--state", type=Path, default=Path("/var/lib/store-room/record.json"))
    args.add_argument("--dry-run", action="store_true")
    args.add_argument("--disk", help="for tests: a command that prints the size and the free bytes")
    args = args.parse_args()

    def look():
        if args.disk:
            return tuple(map(int, subprocess.check_output(args.disk, shell=True, text=True).split()))
        os.sync()
        disk = os.statvfs("/nix/store")
        return disk.f_blocks * disk.f_frsize, disk.f_bavail * disk.f_frsize

    now = time.time()
    size, free = look()
    try:
        record = [r for r in json.loads(args.state.read_text()) if now - KEEP_RECORD < r[0] <= now]
    except (OSError, ValueError):
        record = []

    def write(path, value):
        if not args.dry_run:
            path.parent.mkdir(parents=True, exist_ok=True)
            new = path.with_suffix(".new")
            new.write_text(json.dumps(value))
            new.chmod(0o644)
            new.replace(path)

    def note(at, free):
        record.append([at, size - free])
        write(args.state, record)

    def tell():
        said = {"at": int(time.time()), "size": size, "free": free, "floor": floor, "low": low, "high": high}
        write(args.state.with_name("marks.json"), said)

    if free < GIB // 16:
        FULL.extend(["--option", "gc-reserved-space", "0"])
        RESERVE.unlink(missing_ok=True)
        os.sync()

    def attempt(what):
        try:
            return what()
        except OSError as error:
            print(f"goes on without: {error}", flush=True)

    attempt(lambda: note(now, free))
    floor, low, high = marks(size, args.floor_gib * GIB, record)
    say = lambda text: print(text, flush=True)
    say(f"{free / GIB:.1f} GiB free; floor {floor / GIB:.1f}, low {low / GIB:.1f}, high {high / GIB:.1f}")
    attempt(tell)
    if not args.dry_run:
        say(f"{attempt(lambda: root_shells(now))} dev shells of the last week keep a root")
    if free >= low:
        return 0

    if args.generations and not args.dry_run:
        nix("nix-env", "-p", "/nix/var/nix/profiles/system", "--delete-generations", args.generations)

    def clean():
        nonlocal free
        old, young, age, sizes = garbage(now)
        total = lambda paths: sum(sizes.get(p, 0) for p in paths) / GIB
        say(
            f"garbage: {len(old)} paths older than a day ({total(old):.1f} GiB unpacked), "
            f"{len(young)} younger ({total(young):.1f})"
        )
        if args.dry_run:
            return
        for paths, goal in ((old, high), (young, low)):
            for batch in batches(paths, age, sizes, lambda: goal - free):
                if free >= goal:
                    break
                delete(batch)
                free = look()[1]

    clean()
    for at, env, roots in rooted_shells():
        if free >= low:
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
    if free < floor:
        say("the store has nothing more to give: something else fills this disk")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
