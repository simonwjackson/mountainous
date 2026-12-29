"""Back up the irreplaceable folders of a pool to Borg repositories, one per disk.

  run DISK                  one backup, then the upkeep (the nightly unit)
  check DISK [WHAT...]      the checks that are due, or repository, data, restore
  init DISK                 make the repository on a new disk, once, by hand
  accept DISK               the next run takes what it finds as the new normal
  borg DISK ARG...          borg on that disk's repository, by hand
  key DISK                  print the repository's key, to store beside the passphrase
  change-passphrase DISK... the new one comes from standard input
  status                    when each disk had its last good backup and checks
  stopped UNIT DISK         after a unit: record what was killed

A disk is mounted only while a command uses it, through one handle that is checked
first (pool_backup_disk.py). So there is never an empty folder on the system disk
that a backup could fill, and a disk that dropped off leaves no dead mount behind.

A backup has the name pending-HOST-TIME until all that is asked of it holds. Only
then it becomes HOST-TIME and counts, and only then old ones are thinned out.

Backup, upkeep and each check have a state of their own in STATE/DISK, as plain
files; storage-health-probe.sh reads them, and storage-alert.py tells the phone.
"""

import contextlib
import fcntl
import getpass
import hashlib
import json
import os
import random
import re
import shutil
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

import pool_backup_disk as disks
from pool_backup_disk import Problem

CONFIG = json.loads(Path(os.environ["POOL_BACKUP_CONFIG"]).read_text())
POOL = CONFIG["pool"]
HOST = CONFIG["host"]
PENDING = f"pending-{HOST}"
STATE = Path("/var/lib/pool-backup")
RUN = Path("/run/pool-backup")
DAY = 86400
CHECKS = ("repository", "data", "restore")
# What each unit works on; every one of these has a problem file of its own.
UNITS = {"run": ("run", "upkeep"), "check": CHECKS}
WRONG_PASSPHRASE = 52


def log(text):
    print(text, file=sys.stderr, flush=True)


def out(*args):
    done = subprocess.run(args, capture_output=True, text=True, check=False)
    return done.stdout.strip() if done.returncode == 0 else ""


# ------------------------------------------------------------- state


def state(disk, name):
    return STATE / disk / name


def put(disk, name, text):
    path = state(disk, name)
    path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    fresh = path.with_name(f".{name}.new")
    fresh.write_text(f"{text}\n", errors="backslashreplace")
    fresh.replace(path)


def get(disk, name, default=""):
    try:
        return state(disk, name).read_text().strip()
    except FileNotFoundError:
        return default


def drop(disk, name):
    state(disk, name).unlink(missing_ok=True)


def age(disk, name):
    """Seconds since the time in a state file; None when it was never written."""
    text = get(disk, name)
    return time.time() - int(text) if text else None


def stamp(disk, name):
    put(disk, name, int(time.time()))


# ------------------------------------------------------------- pool, sources, clock


def look_at_pool():
    """The sources that can be backed up, and what is wrong with the others.

    A Problem when the folder is not the pool itself: the kernel is asked for the
    UUID of what is mounted there, not whether the pool exists somewhere.
    """
    mount = POOL["mountPoint"]
    root = out("findmnt", "-nro", "FSROOT", "--mountpoint", mount)
    if root != "/" or os.path.islink(mount) or disks.filesystem_uuid(mount) != POOL["uuid"]:
        raise Problem(f"the pool is not mounted at {mount}, so nothing was backed up")
    fit, doubts = [], []
    for source in CONFIG["sources"]:
        wrong = unfit(Path(mount), source)
        if wrong:
            doubts.append(f"{source} {wrong}")
        else:
            fit.append(source)
    if not fit:
        raise Problem(f"the pool has nothing to back up: {'; '.join(doubts)}")
    return fit, doubts


def unfit(mount, source):
    """Why a source is not the real folder or file on the pool; None when it is."""
    path = mount
    for part in Path(source).parts:
        path /= part
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            return "is gone"
        if stat.S_ISLNK(mode):
            return "is only a link"
        if stat.S_ISDIR(mode) and disks.filesystem_uuid(path) != POOL["uuid"]:
            return "is not on the pool"
    if stat.S_ISDIR(mode):
        with os.scandir(path) as entries:
            return None if next(entries, None) else "is empty"
    if not stat.S_ISREG(mode):
        return "is neither a folder nor a file"
    return None if path.stat().st_size else "is empty"


def clock():
    """The time, and the time since the start of the machine, which nobody sets."""
    boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    return {"time": time.time(), "up": time.clock_gettime(time.CLOCK_BOOTTIME), "boot": boot}


def clock_doubt(before, now):
    passed = now["time"] - before["time"]
    if passed < -60:
        return f"the clock went back {-passed / 3600:.1f} h"
    if before["boot"] == now["boot"] and abs(passed - (now["up"] - before["up"])) > 600:
        return f"the clock jumped {(passed - (now['up'] - before['up'])) / 3600:.1f} h ahead"
    if passed > 60 * DAY:
        return f"the clock says {passed / DAY:.0f} days since the last good backup"
    return None


def shrunk(before, now):
    """Sources with far fewer files or bytes than in the last good backup."""
    least = 1 - CONFIG["maxShrinkPercent"] / 100
    found = []
    for source, (files, size) in before.items():
        if source not in CONFIG["sources"]:
            continue
        new_files, new_size = now.get(source, (0, 0))
        if new_files < files * least or new_size < size * least:
            found.append(f"{source} shrank from {files} files, {size / 1e9:.1f} GB to {new_files} files, {new_size / 1e9:.1f} GB")
    return found


# ------------------------------------------------------------- borg


@contextlib.contextmanager
def mounted(disk, wait):
    """The disk's folder, mounted for this process alone."""
    RUN.mkdir(mode=0o700, exist_ok=True)
    with open(RUN / f"{disk}.lock", "w") as lock:
        until = time.time() + wait
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.time() >= until:
                    raise Problem("another command still uses the disk") from None
                time.sleep(5)
        facts = CONFIG["disks"][disk]
        with disks.mounted(CONFIG, facts["serial"], facts["uuid"], RUN / disk) as folder:
            yield folder


def secret_file():
    credentials = os.environ.get("CREDENTIALS_DIRECTORY")
    return f"{credentials}/passphrase" if credentials else CONFIG["passphraseFile"]


def environment(folder, passphrase=None, new=None):
    """Borg's settings; the passphrase of the secret unless one is given."""
    found = {k: v for k, v in os.environ.items() if not k.startswith("BORG_")}
    found |= {
        "BORG_REPO": f"{folder}/borg",
        "BORG_BASE_DIR": str(STATE / "borg"),
        "BORG_EXIT_CODES": "modern",
        # The network card in use must not decide whose lock it is.
        "BORG_HOST_ID": HOST,
        "LANG": "C.UTF-8",
        "TZ": "UTC",
    }
    if passphrase is None:
        found["BORG_PASSCOMMAND"] = f"cat {secret_file()}"
    else:
        found["BORG_PASSPHRASE"] = passphrase
    # Without this one Borg takes the old passphrase for the new one as well.
    return found if new is None else found | {"BORG_NEW_PASSPHRASE": new}


def borg(folder, *args, cwd=None, env=None):
    """Runs borg; returns (exit code, what it said as (id, text, level))."""
    said = []
    with subprocess.Popen(
        ["borg", "--log-json", *args], env=env or environment(folder), cwd=cwd,
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    ) as process:
        for line in process.stderr:
            try:
                entry = json.loads(line)
            except ValueError:
                entry = {"levelname": "NOTE", "message": line.decode(errors="replace").strip()}
            text = entry.get("message", "")
            if entry.get("levelname") in ("NOTE", "WARNING", "ERROR", "CRITICAL"):
                said.append((entry.get("msgid", ""), text, entry["levelname"]))
                if len(said) <= 200:
                    log(f"borg: {text}")
    return process.returncode, said


def must(what, folder, *args, **kw):
    code, said = borg(folder, *args, **kw)
    if code != 0:
        raise Problem(f"{what} failed: {short(said) or f'borg ended with {code}'}")


def short(said):
    # Borg's own words before a trace of Python.
    lines = [line.strip() for _, text, _ in said for line in text.splitlines() if line.strip()]
    said = [entry for entry in said if entry[2] != "NOTE"] or said
    first = said[0][1].splitlines()[0] if said and said[0][1] else ""
    if first == "Local Exception":
        first = next((line for line in lines if re.match(r"\w*(Error|Exception): ", line)), first)
    return first[:200]


def require_repository(disk, folder):
    config = folder / "borg" / "config"
    if not config.is_file():
        raise Problem("there is no repository on the disk; it is made once, by hand")
    found = re.search(r"^id = (\w+)$", config.read_text(), re.M)
    if not found or found[1] != get(disk, "repository-id"):
        raise Problem("the repository on the disk is not the one that was made here")
    # The lock above is ours, so a lock in the repository is from a run that died.
    must("removing the lock of a run that died", folder, "break-lock")


def archives(folder):
    """The good backups, the oldest first."""
    listing = subprocess.run(
        ["borg", "list", "--json", "--glob-archives", f"{HOST}-*"],
        env=environment(folder), capture_output=True, text=True, check=False,
    )
    if listing.returncode != 0:
        raise Problem("the list of backups cannot be read")
    return [a["name"] for a in json.loads(listing.stdout)["archives"]]


def source_of(path):
    return next((s for s in CONFIG["sources"] if path == s or path.startswith(f"{s}/")), "")


def entries(folder, archive):
    """Each regular file of a backup: whether it is a hard link to an earlier one
    (Borg gives those the size 0), its size and its path."""
    command = ["borg", "list", "--format", "{mode} {size} {bpath}{NUL}", f"::{archive}"]
    with subprocess.Popen(command, env=environment(folder), stdout=subprocess.PIPE) as process:
        rest = b""
        while block := process.stdout.read(1 << 20):
            *found, rest = (rest + block).split(b"\0")
            for entry in found:
                if entry.startswith((b"-", b"h")):
                    mode, size, path = os.fsdecode(entry).split(" ", 2)
                    yield mode[0] == "h", int(size), path
    if process.returncode != 0:
        raise Problem(f"the list of files in {archive} cannot be read")


# ------------------------------------------------------------- backup


def warned(kind, text):
    """The path that a warning of `borg create` is about."""
    if kind == "FileChangedWarning":
        return text.removesuffix(": file changed while we backed it up")
    if kind == "BackupRaceConditionError":
        return re.sub(r": file type or inode changed while .*$", "", text, flags=re.S)
    return re.sub(r": (\w+: )?\[Errno \d+\].*$", "", text, flags=re.S)


def missed(path, started):
    """Whether a file that Borg did not find was there all the time. One that is
    gone was not, nor one that somebody made anew after the pass began."""
    # Borg writes "?" for a byte that is not UTF-8, so such a name proves nothing.
    if "?" in path:
        return True
    try:
        return os.lstat(f"{POOL['mountPoint']}/{path}").st_ctime < started
    except (FileNotFoundError, NotADirectoryError):
        return False


def create(folder, sources):
    """One pending backup: its name, the files that changed while Borg read them,
    those that were gone, and those that it could not read."""
    name = f"{PENDING}-{time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime())}"
    excludes = [f"--exclude={e}" for e in CONFIG["exclude"]]
    started = time.time()
    code, said = borg(
        folder, "create", "--compression", CONFIG["compression"], *excludes, f"::{name}", "--", *sources,
        cwd=POOL["mountPoint"],
    )
    if code not in (0, 1) and not 100 <= code < 128:
        raise Problem(f"the backup broke off: {short(said) or f'borg ended with {code}'}")
    changed, gone, unread = [], [], []
    for kind, text, _ in said:
        path = warned(kind, text)
        if kind == "FileChangedWarning":
            changed.append(path)
        elif kind in ("BackupFileNotFoundError", "BackupRaceConditionError"):
            (unread if missed(path, started) else gone).append(path)
        else:
            unread.append(text)
    return name, changed, gone, unread


def settled(disk, folder, sources):
    """A pending backup of a pool in use. When files changed, went or did not read,
    a second pass, which reads little more than those, takes them in peace.

    A file that also changed in the second pass is in the backup as it was read,
    and named. A file that is there and in no pass is a doubt.
    """
    name, changed, gone, unread = create(folder, sources)
    if changed or gone or unread:
        log(f"{len(changed) + len(gone) + len(unread)} files moved under the first pass; a second one")
        time.sleep(1)
        name, changed, gone, unread = create(folder, sources)
    notes = [f"changed while it was read: {p}" for p in changed] + [f"gone or made anew while it was read: {p}" for p in gone]
    put(disk, "unsettled", "\n".join(notes))
    put(disk, "unsettled-count", len(notes))
    for note in notes[:200]:
        log(note)
    return name, [f"{len(unread)} files could not be read, first: {unread[0][:200]}"] if unread else []


def backup(disk):
    start = clock()
    fit, doubts = look_at_pool()
    if before := get(disk, "clock"):
        doubts += filter(None, [clock_doubt(json.loads(before), start)])
    with mounted(disk, wait=7200) as folder:
        require_repository(disk, folder)
        name, unread = settled(disk, folder, fit)
        coverage = {}
        for _, size, path in entries(folder, name):
            count = coverage.setdefault(source_of(path), [0, 0])
            count[0] += 1
            count[1] += size
        # The pool, a folder or the clock can also change under a run.
        doubts += unread + [d for d in look_at_pool()[1] if d not in doubts]
        doubts += [f"{source} has no file in the backup" for source in fit if source not in coverage]
        doubts += shrunk(json.loads(get(disk, "coverage", "{}")), coverage)
        doubts += filter(None, [clock_doubt(start, clock())])
        good = name.removeprefix("pending-")
        if any(other >= good for other in archives(folder)):
            doubts.append("the disk has a backup from the future")
        if doubts:
            raise Problem(f"not counted as good, and nothing thinned out: {'; '.join(dict.fromkeys(doubts))}")
        must("naming the good backup", folder, "rename", f"::{name}", good)
        if subprocess.run(["sync", "-f", str(folder)], check=False).returncode != 0:
            raise Problem("the disk did not take the last writes")
    # Here the disk has unmounted, so all of it is written.
    end = clock()
    stamp(disk, "last-good")
    put(disk, "coverage", json.dumps(coverage))
    put(disk, "clock", json.dumps(end))
    log(f"{good} is on the disk after {int(end['up'] - start['up'])} s")


def upkeep(disk):
    """Thins out old backups. Only ever called right after a good one."""
    with mounted(disk, wait=7200) as folder:
        require_repository(disk, folder)
        keep = [f"--keep-{unit}={n}" for unit, n in CONFIG["keep"].items()]
        must("thinning out old backups", folder, "prune", "--glob-archives", f"{HOST}-*", *keep)
        must("removing backups that did not count", folder, "prune", "--glob-archives", f"{PENDING}-*", "--keep-within=14d")
        must("freeing the space of old backups", folder, "compact")
        room = shutil.disk_usage(folder)
        put(disk, "room", f"{room.used} {room.total}")
    if room.free * 100 < room.total * CONFIG["minFreePercent"]:
        raise Problem(f"the disk is almost full, less than {CONFIG['minFreePercent']} % is free")
    stamp(disk, "last-upkeep")


# ------------------------------------------------------------- checks


def due(disk):
    """The checks that this night asks for."""
    old = lambda name: age(disk, name) or age(disk, "since") or 0
    today = time.strftime("%a", time.gmtime()) == CONFIG["disks"][disk]["checkDay"]
    found = [
        what for what in ("repository", "data")
        if (today and old(f"last-{what}") > 2 * DAY) or old(f"last-{what}") > 9 * DAY
    ]
    # The first one comes right after the first backup.
    if age(disk, "last-restore") is None or age(disk, "last-restore") > 30 * DAY:
        found.append("restore")
    return found


def newest(folder):
    found = archives(folder)
    if not found:
        raise Problem("there is no good backup on the disk")
    return found[-1]


def check_repository(disk):
    with mounted(disk, wait=7200) as folder:
        require_repository(disk, folder)
        must("the weekly check of the repository", folder, "check", "--repository-only")
    stamp(disk, "last-repository")
    log("the repository is sound")


def pattern(path):
    """A line for borg's pattern file that means this path.

    Borg lists a byte that is not UTF-8 as "?", so a "?" here can be any character.
    """
    if path.isprintable() and path == path.strip() and "?" not in path:
        return f"+ pf:{path}"
    letter = lambda c: c if c.isalnum() and c.isascii() else r"[\s\S]" if c == "?" else f"\\U{ord(c):08x}"
    exact = "".join(map(letter, path))
    return f"+ re:^{exact}\\Z"


def check_data(disk):
    """Reads back, decrypts and verifies one part of the newest backup.

    `borg check --verify-data` can only do the whole repository at once, which is
    half a day on these disks. `extract --dry-run` does the same to each block of
    the files it is given.
    """
    parts = CONFIG["dataParts"]
    part = int(get(disk, "data-part", "0")) % parts
    patterns, count = STATE / disk / "patterns", 0
    with mounted(disk, wait=7200) as folder:
        require_repository(disk, folder)
        archive = newest(folder)
        try:
            with open(patterns, "w", errors="replace") as lines:
                for _, _, path in entries(folder, archive):
                    if int.from_bytes(hashlib.blake2s(os.fsencode(path)).digest()[:4]) % parts == part:
                        lines.write(f"{pattern(path)}\n")
                        count += 1
                lines.write("- re:.\n")
            if count:
                must(f"reading back part {part + 1} of the data", folder, "extract", "--dry-run",
                     "--patterns-from", str(patterns), f"::{archive}")
        finally:
            patterns.unlink(missing_ok=True)
    put(disk, "data-part", (part + 1) % parts)
    stamp(disk, "last-data")
    log(f"part {part + 1} of {parts} reads back, {count} files")


def sample(found):
    """A few random files, some of every source, no more bytes than the limit.

    No hard link: Borg gives it no size and would restore the file behind it,
    which can be any size. The file behind it is in the draw itself. No name with
    "?" either, see pattern().
    """
    limit, most = CONFIG["restoreBytes"], CONFIG["restoreFiles"]
    kept, seen = {}, {}
    for linked, size, path in found:
        if linked or size > limit or "?" in path:
            continue
        source = source_of(path)
        # A fair draw from a list of unknown length.
        seen[source] = seen.get(source, 0) + 1
        some = kept.setdefault(source, [])
        if len(some) < most:
            some.append((size, path))
        elif (at := random.randrange(seen[source])) < most:
            some[at] = (size, path)
    for some in kept.values():
        random.shuffle(some)
    picked, total = [], 0
    while len(picked) < most and any(kept.values()):
        for some in kept.values():
            if some and len(picked) < most:
                size, path = some.pop()
                if total + size <= limit:
                    picked.append(path)
                    total += size
    return picked, total


def check_restore(disk):
    """Restores a few random files, some of every source, and compares them."""
    place = STATE / disk / "restore"
    shutil.rmtree(place, ignore_errors=True)
    look_at_pool()
    try:
        with mounted(disk, wait=7200) as folder:
            require_repository(disk, folder)
            archive = newest(folder)
            picked, total = sample(entries(folder, archive))
            # Without a path borg restores everything, 950 GB, to the system disk.
            if not picked:
                raise Problem("the monthly restore found no file to restore")
            if shutil.disk_usage(STATE).free < 2 * total + (1 << 30):
                raise Problem("the monthly restore has no room on the system disk")
            place.mkdir(mode=0o700)
            must("the monthly restore", folder, "extract", "--sparse", f"::{archive}", "--",
                 *[f"pf:{p}" for p in picked], cwd=place)
        same, moved_on = compare(place, picked)
    finally:
        shutil.rmtree(place, ignore_errors=True)
    if not same:
        raise Problem("the monthly restore had no file to compare")
    stamp(disk, "last-restore")
    log(f"{same} restored files equal the pool, {total} bytes; {moved_on} changed on the pool since the backup")


def compare(place, picked):
    same, moved_on = 0, 0
    for path in picked:
        source, copy = Path(POOL["mountPoint"], path), place / path
        if not copy.is_file():
            raise Problem(f"the restore did not bring back {path}")
        try:
            before = source.stat()
            changed = (before.st_size, before.st_mtime_ns) != (copy.stat().st_size, copy.stat().st_mtime_ns)
            equal = changed or subprocess.run(["cmp", "-s", source, copy], check=False).returncode == 0
            changed = changed or source.stat().st_mtime_ns != before.st_mtime_ns
        except FileNotFoundError:
            changed = equal = True
        if changed:
            moved_on += 1
        elif not equal:
            raise Problem(f"a restored file differs from the one on the pool: {path}")
        else:
            same += 1
    return same, moved_on


def check(disk, asked):
    if not get(disk, "last-good"):
        log("no good backup yet, so nothing to check")
        return 0
    work = {"repository": check_repository, "data": check_data, "restore": check_restore}
    todo = asked or due(disk)
    if set(todo) - set(work):
        sys.exit(f"pool-backup: the checks are {', '.join(work)}")
    # One that is not due keeps what it found last time.
    return max([recorded(disk, what, lambda what=what: work[what](disk)) for what in todo], default=0)


# ------------------------------------------------------------- by hand


def export_key(disk, folder, passphrase=None):
    export = state(disk, "repository-key")
    fresh = export.with_name(".repository-key.new")
    fresh.unlink(missing_ok=True)
    fresh.touch(mode=0o600)
    must("exporting the key", folder, "key", "export", "::", str(fresh), env=environment(folder, passphrase))
    fresh.replace(export)


def init(disk):
    with mounted(disk, wait=0) as folder:
        if (folder / "borg").exists():
            raise Problem("there is a repository on the disk already")
        must("making the repository", folder, "init", "--encryption", "repokey-blake2")
        # Room to delete something when the disk is full.
        must("setting the reserve", folder, "config", "::", "additional_free_space", CONFIG["reserve"])
        config = (folder / "borg" / "config").read_text()
        put(disk, "repository-id", re.search(r"^id = (\w+)$", config, re.M)[1])
        shutil.copyfile(CONFIG["runbook"], folder / "RESTORE.md")
        export_key(disk, folder)
        subprocess.run(["sync", "-f", str(folder)], check=True)
    for old in ("coverage", "clock", "last-good", "last-restore"):
        drop(disk, old)
    stamp(disk, "since")
    log(f"The repository is made. Store its key beside the passphrase: pool-backup key {disk}")


def opens(folder, passphrase):
    code, _ = borg(folder, "list", "--last", "1", env=environment(folder, passphrase))
    if code not in (0, WRONG_PASSPHRASE):
        raise Problem("the repository does not open, for another reason than the passphrase")
    return code == 0


def change_passphrase(names):
    """Gives each repository a new passphrase and proves it. Can be run again
    after it broke off: a repository that has the new one already is left alone."""
    if sys.stdin.isatty():
        new = getpass.getpass("New passphrase: ")
        if getpass.getpass("Again: ") != new:
            raise Problem("the two are not the same; nothing was changed")
    else:
        new = sys.stdin.readline().rstrip("\n")
    old = Path(secret_file()).read_text().rstrip("\n")
    if len(new) < 16 or new != new.strip():
        raise Problem("the new passphrase needs 16 characters or more, without a space at an end; nothing was changed")
    if new == old:
        raise Problem("the new passphrase is the old one; nothing was changed")
    for disk in names:
        with mounted(disk, wait=0) as folder:
            require_repository(disk, folder)
            if not opens(folder, new) and not opens(folder, old):
                raise Problem(f"{disk} opens with neither passphrase; nothing was changed")
    for disk in names:
        with mounted(disk, wait=0) as folder:
            if not opens(folder, new):
                must("changing the passphrase", folder, "key", "change-passphrase", env=environment(folder, old, new))
            if not opens(folder, new) or opens(folder, old):
                raise Problem(f"{disk} did not take the new passphrase")
            export_key(disk, folder, new)
            subprocess.run(["sync", "-f", str(folder)], check=True)
        log(f"{disk} has the new passphrase, and its key is exported again: pool-backup key {disk}")
    if left := [name for name in CONFIG["disks"] if name not in names]:
        log(f"NOT changed: {', '.join(left)}")


def by_hand(disk, args):
    if "change-passphrase" in args:
        raise Problem("borg would keep the old one here; use pool-backup change-passphrase")
    with mounted(disk, wait=0) as folder:
        # Ctrl-C is for borg; this process then still has to unmount.
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        reset = lambda: signal.signal(signal.SIGINT, signal.SIG_DFL)
        return subprocess.run(["borg", *args], env=environment(folder), preexec_fn=reset, check=False).returncode


def show_status():
    when = lambda disk, name: time.strftime("%F %H:%M UTC", time.gmtime(int(get(disk, name)))) if get(disk, name) else "never"
    for disk, facts in CONFIG["disks"].items():
        there = Path(disks.by_id(CONFIG, facts["serial"])).is_block_device()
        print(f"{disk} ({facts['serial']}): {'attached' if there else 'NOT ATTACHED'}")
        for label, name in (("last good backup", "last-good"), ("old ones thinned", "last-upkeep"),
                            ("repository checked", "last-repository"), ("data part checked", "last-data"),
                            ("restore compared", "last-restore")):
            print(f"  {label:20}{when(disk, name)}")
        if room := get(disk, "room").split():
            print(f"  {'used':20}{int(room[0]) / 1e9:.0f} of {int(room[1]) / 1e9:.0f} GB")
        if int(get(disk, "unsettled-count", "0")):
            print(f"  {'files in motion':20}{get(disk, 'unsettled-count')}, named in {state(disk, 'unsettled')}")
        for kinds in UNITS.values():
            for kind in kinds:
                if problem := get(disk, f"problem-{kind}"):
                    print(f"  PROBLEM ({kind}): {problem}")


# ------------------------------------------------------------- commands


def recorded(disk, kind, work):
    """Runs one piece of work and leaves what the probe has to say about it."""
    put(disk, f"running-{kind}", "")
    try:
        work()
    except Exception as error:  # noqa: BLE001 - a crash must reach the phone too
        text = str(error) if isinstance(error, Problem) else f"it crashed: {type(error).__name__}: {error}"
        put(disk, f"problem-{kind}", " ".join(text.split()))
        drop(disk, f"running-{kind}")
        log(f"{disk}: {text}")
        return 1
    drop(disk, f"problem-{kind}")
    drop(disk, f"running-{kind}")
    return 0


def stopped(unit, disk):
    for kind in UNITS[unit]:
        if state(disk, f"running-{kind}").exists():
            put(disk, f"problem-{kind}", "it was stopped before it was done")
            drop(disk, f"running-{kind}")


def main(args):
    if os.geteuid() != 0:
        sys.exit("pool-backup: only root can do this")
    command, rest = (args[0], args[1:]) if args else ("help", [])
    if command == "status":
        return show_status()
    if command not in ("run", "check", "stopped", "init", "accept", "borg", "key", "change-passphrase") or not rest:
        sys.exit(__doc__)
    if command == "stopped":
        return stopped(*rest)
    disk, *more = rest
    if unknown := [d for d in (rest if command == "change-passphrase" else [disk]) if d not in CONFIG["disks"]]:
        sys.exit(f"pool-backup: no disk {unknown[0]}; there are {', '.join(CONFIG['disks'])}")
    if command == "run":
        return recorded(disk, "run", lambda: backup(disk)) or recorded(disk, "upkeep", lambda: upkeep(disk))
    if command == "check":
        return check(disk, more)
    try:
        if command == "init":
            return init(disk)
        if command == "borg":
            return by_hand(disk, more)
        if command == "change-passphrase":
            return change_passphrase(rest)
        if command == "accept":
            drop(disk, "coverage")
            drop(disk, "clock")
            log("The next run compares with nothing. Start it: systemctl start pool-backup-run-" + disk)
            return 0
        print(state(disk, "repository-key").read_text())
    except (Problem, FileNotFoundError) as error:
        sys.exit(f"pool-backup: {disk}: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
