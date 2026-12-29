"""Back up the irreplaceable folders of a pool to Borg repositories, one per disk.

  run DISK                  one backup, then the upkeep (the nightly unit)
  check DISK [WHAT...]      the checks that are due, or repository, data, restore
  selftest DISK             a long self-test of the disk itself (its unit, before formatting)
  temperatures DISK         what the runs watch, and the limits
  init DISK                 make the repository on a new disk, once, by hand
  accept DISK               allow, once, the losses that the last run was rejected for
  accept-clock DISK         allow, once, the clock that the last run was rejected for
  borg DISK ARG...          borg on that disk's repository, by hand
  key DISK                  print the repository's key, to store beside the passphrase
  change-passphrase DISK... the new one comes from standard input
  status                    when each disk had its last good backup and checks
  stopped UNIT DISK         after a unit: record what was killed

A disk is mounted only while a command uses it, through one handle that is checked
first (pool_backup_disk.py). So there is never an empty folder on the system disk
that a backup could fill, and a disk that dropped off leaves no dead mount behind.

A backup has the name pending-HOST-TIME until all that is asked of it holds. Only
then it becomes HOST-TIME and counts, and only then old ones are thinned out. What
Borg says is not enough for that: `prove` compares the backup with the pool, file
by file. Everything later trusts only that name.

A run, a check and a self-test go on only while the processor and the disks are
cool (pool_backup_smart.py).

Backup, upkeep and each check have a state of their own in STATE/DISK, as plain
files; storage-health-probe.sh reads them, and storage-alert.py tells the phone.
"""

import array
import ast
import bisect
import calendar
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
import pool_backup_smart as smart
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
UNITS = {"run": ("run", "upkeep", "space"), "check": CHECKS, "selftest": ("selftest",)}
# A pool in use changes under a pass. What did gets another one.
PASSES = 3
# An approval is for one run, and not for long.
APPROVAL = 2 * DAY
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
    with open(fresh, "w", errors="backslashreplace") as file:
        file.write(f"{text}\n")
        file.flush()
        os.fsync(file.fileno())
    fresh.replace(path)
    keep_names(path.parent)


def keep_names(folder):
    """What came or went in a folder is still so after a loss of power."""
    fd = os.open(folder, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def get(disk, name, default=""):
    try:
        return state(disk, name).read_text().strip()
    except FileNotFoundError:
        return default


def drop(disk, name):
    with contextlib.suppress(FileNotFoundError):
        state(disk, name).unlink()
        keep_names(state(disk, name).parent)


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


def mounts():
    lines = Path("/proc/self/mountinfo").read_text().splitlines()
    return [re.sub(r"\\(\d{3})", lambda code: chr(int(code[1], 8)), line.split()[4]) for line in lines]


def unfit(mount, source):
    """Why a source is not the real folder or file on the pool; None when it is.

    The pool itself is mounted at `mount`. So with nothing mounted on the way to the
    source, on it or in it, all of it is the pool's.
    """
    path = mount
    for part in Path(source).parts:
        path /= part
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            return "is gone"
        if stat.S_ISLNK(mode):
            return "is only a link"
        if str(path) in mounts():
            return "has something mounted over it"
    if any(place.startswith(f"{path}/") for place in mounts()):
        return "has something mounted in it"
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
    """Sources with far fewer files or bytes than before: {source: text}."""
    least = 1 - CONFIG["maxShrinkPercent"] / 100
    found = {}
    for source, (files, size) in before.items():
        if source not in CONFIG["sources"]:
            continue
        new_files, new_size = now.get(source, (0, 0))
        if new_files < files * least or new_size < size * least:
            found[source] = f"{source} shrank from {files} files, {size / 1e9:.1f} GB to {new_files} files, {new_size / 1e9:.1f} GB"
    return found


def baseline(history, now):
    """The most that each source had in a good backup of the last 30 days, so that
    many small losses count as the large one that they are."""
    most = {}
    recent = [entry for entry in history if now - entry["time"] < 30 * DAY] or history[-1:]
    for entry in recent:
        for source, (files, size) in entry["sources"].items():
            had = most.get(source, (0, 0))
            most[source] = (max(had[0], files), max(had[1], size))
    return most


def allowed(approval, source, now):
    """Whether an approval covers this source with what it has now, and no less."""
    seen = (approval or {}).get("sources", {}).get(source)
    have = now.get(source, (0, 0))
    return bool(seen) and have[0] >= seen[0] and have[1] >= seen[1]


def take_approval(disk, kind):
    """An approval is used up by the first run that sees it, good or not. Its time
    is counted by the machine's own running time, as the clock can be the doubt."""
    text = get(disk, f"approved-{kind}")
    drop(disk, f"approved-{kind}")
    if not text:
        return None
    approval, now = json.loads(text), clock()
    if approval["at"]["boot"] != now["boot"] or now["up"] - approval["at"]["up"] > APPROVAL:
        log(f"the approval ({kind}) is too old and does not count")
        return None
    return approval


# ------------------------------------------------------------- pool against backup


class Numbers:
    """Millions of names or inodes in a few bytes each."""

    def __init__(self):
        self.all = array.array("Q")

    def add(self, item):
        self.all.append(item if isinstance(item, int) else self.of(item))

    def freeze(self):
        self.all = array.array("Q", sorted(self.all))
        return self

    def __contains__(self, item):
        item = item if isinstance(item, int) else self.of(item)
        at = bisect.bisect_left(self.all, item)
        return at < len(self.all) and self.all[at] == item

    @staticmethod
    def of(text):
        return int.from_bytes(hashlib.blake2b(os.fsencode(text), digest_size=8).digest())


def walk(sources, unread):
    """Everything on the pool that belongs in the backup: (path, lstat)."""
    root = POOL["mountPoint"]
    todo = list(sources)
    while todo:
        path = todo.pop()
        if path in CONFIG["exclude"]:
            continue
        try:
            facts = os.lstat(f"{root}/{path}")
            # Borg leaves sockets out without a word; there is nothing in them.
            if stat.S_ISSOCK(facts.st_mode):
                continue
            yield path, facts
            if stat.S_ISDIR(facts.st_mode):
                todo += [f"{path}/{name}" for name in os.listdir(f"{root}/{path}")]
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError as error:
            unread.append(f"{path}: {error.strerror}")


class Inventory:
    """What is on the pool at one moment, by name and by inode."""

    def __init__(self):
        self.names, self.inodes = Numbers(), Numbers()

    def add(self, path, facts):
        self.names.add(path)
        self.inodes.add(facts.st_ino)

    def freeze(self):
        self.names.freeze()
        self.inodes.freeze()
        return self


def inventory(sources):
    found = Inventory()
    for path, facts in walk(sources, []):
        found.add(path, facts)
    return found.freeze()


def prove(listing, sources, before, started):
    """Compares a backup with the pool: (coverage, what is wrong, inventory now).

    All that was on the pool when the pass began and still is has to be in the
    backup, under its name of now and, for a file that nobody touched since, with
    its size. That finds what was skipped, replaced, moved past Borg or read in
    part, also when Borg said nothing. What came later is for the next backup.
    """
    names, sizes, coverage = Numbers(), Numbers(), {}
    for mode, size, path in listing:
        kind = "-" if mode in "-h" else mode
        names.add(f"{kind} {path}")
        if kind == "-":
            # Borg gives a hard link to an earlier file no size.
            sizes.add(f"{'linked' if mode == 'h' else size} {path}")
            count = coverage.setdefault(source_of(path), [0, 0])
            count[0] += 1
            count[1] += size
    names.freeze()
    sizes.freeze()
    wrong, now = [], Inventory()
    for path, facts in walk(sources, wrong):
        now.add(path, facts)
        kind = stat.filemode(facts.st_mode)[0]
        if f"{kind} {path}" not in names:
            if path in before.names or facts.st_ino in before.inodes:
                wrong.append(f"{path}: not in the backup")
        elif kind == "-" and facts.st_ctime < started:
            if f"{facts.st_size} {path}" not in sizes and f"linked {path}" not in sizes:
                wrong.append(f"{path}: in the backup with another size")
    return coverage, wrong, now.freeze()


# ------------------------------------------------------------- borg


@contextlib.contextmanager
def locked(disk, wait):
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
        yield


@contextlib.contextmanager
def mounted(disk, wait):
    """The disk's folder, mounted for this process alone."""
    with locked(disk, wait):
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
            if entry.get("name") == "borg.output.list":
                said.append(("listed", "", "INFO"))
            elif entry.get("levelname") in ("NOTE", "WARNING", "ERROR", "CRITICAL"):
                said.append((entry.get("msgid", ""), text, entry["levelname"]))
                if len(said) <= 200:
                    log(f"borg: {text}")
    return process.returncode, said


def must(what, folder, *args, **kw):
    """Runs borg, where a mere warning is a failure too. Returns how many things
    it listed, for a command with --list."""
    code, said = borg(folder, *args, **kw)
    listed = sum(1 for kind, _, _ in said if kind == "listed")
    if code != 0:
        raise Problem(f"{what} failed: {short(said) or f'borg ended with {code}'}")
    return listed


def short(said):
    # Borg's own words before a trace of Python.
    said = [entry for entry in said if entry[0] != "listed"]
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
    # A run that was killed while it made room left no reserve.
    if f"\nadditional_free_space = {CONFIG['reserve']}\n" not in config.read_text():
        set_reserve(folder, CONFIG["reserve"])
    # A good name that was never finished does not count, so nothing may choose it.
    if unfinished := get(disk, "promoting"):
        if unfinished in archives(folder):
            must("taking back an unfinished name", folder, "rename", f"::{unfinished}", f"pending-{unfinished}")
            flush(folder)
        drop(disk, "promoting")


def set_reserve(folder, size):
    """Space that borg leaves free. Below it borg refuses every change, also the
    removal of backups."""
    must("setting the reserve", folder, "config", "::", "additional_free_space", size)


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
    """Each thing in a backup: its kind as in `ls -l`, its size and its path. The
    kind h is a hard link to an earlier file; Borg gives those the size 0.

    Borg prints a byte that is not UTF-8 as "?". With !a it writes the path as
    Python does, so two such names stay two names."""
    command = ["borg", "list", "--format", "{mode} {size} {bpath!a}{NUL}", f"::{archive}"]
    with subprocess.Popen(command, env=environment(folder), stdout=subprocess.PIPE) as process:
        rest = b""
        while block := process.stdout.read(1 << 20):
            *found, rest = (rest + block).split(b"\0")
            for entry in found:
                mode, size, path = entry.decode("ascii").split(" ", 2)
                yield mode[0], int(size), ast.literal_eval(path)
    if process.returncode != 0 or rest:
        raise Problem(f"the list of files in {archive} cannot be read")


# ------------------------------------------------------------- backup


def warned(kind, text):
    """The path that a warning of `borg create` is about."""
    if kind == "FileChangedWarning":
        return text.removesuffix(": file changed while we backed it up")
    if kind == "BackupRaceConditionError":
        return re.sub(r": file type or inode changed while .*$", "", text, flags=re.S)
    return re.sub(r": (\w+: )?\[Errno \d+\].*$", "", text, flags=re.S)


def create(folder, sources):
    """One pending backup: its name, the files that were gone when Borg came to
    them, and all else that Borg was not content with."""
    name = f"{PENDING}-{time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime())}"
    excludes = [f"--exclude=pp:{e}" for e in CONFIG["exclude"]]
    code, said = borg(
        folder, "create", "--compression", CONFIG["compression"], *excludes, f"::{name}", "--", *sources,
        cwd=POOL["mountPoint"],
    )
    if code not in (0, 1) and not 100 <= code < 128:
        raise Problem(f"the backup broke off: {short(said) or f'borg ended with {code}'}")
    gone, wrong = [], []
    for kind, text, _ in said:
        # A file that is really gone is no loss. One that is there, or whose name
        # Borg could not write (it puts "?"), was skipped.
        path = warned(kind, text)
        skipped = kind in ("BackupFileNotFoundError", "BackupRaceConditionError")
        if skipped and "?" not in path and not os.path.lexists(f"{POOL['mountPoint']}/{path}"):
            gone.append(path)
        else:
            wrong.append(text)
    if code and not said:
        wrong.append(f"borg ended with {code} and did not say why")
    return name, gone, wrong


def settled(disk, folder, sources):
    """A pending backup and what is wrong with it: (name, coverage, wrong).

    A pass in which anything was wrong is followed by another one, which reads
    little more than what changed. A file that Borg could not read in peace in any
    pass may be torn, so that backup does not count.
    """
    before, last = inventory(sources), None
    for left in reversed(range(PASSES)):
        started = time.time()
        name, gone, wrong = create(folder, sources)
        coverage, differs, before = prove(entries(folder, name), sources, before, started)
        wrong += differs
        if last:
            must("removing the pass before", folder, "delete", f"::{last}")
        if not wrong or not left:
            break
        log(f"{len(wrong)} files moved under this pass; another one")
        last = name
        time.sleep(1)
    put(disk, "unsettled", "\n".join([*wrong, *(f"{path}: went while it was read" for path in gone)]))
    for text in wrong[:200]:
        log(text)
    return name, coverage, wrong


def last_history(disk, folder, good):
    """The coverage of the good backups. One of the last 30 days, or the newest, that
    the state does not know is counted again from the disk: no memory is no permission."""
    history = json.loads(get(disk, "coverage", "[]"))
    known = {entry["archive"] for entry in history}
    for name in good:
        if name in known or (name != good[-1] and time.time() - archive_time(name) > 30 * DAY):
            continue
        log(f"counting {name} again")
        sources = {}
        for mode, size, path in entries(folder, name):
            if mode in "-h":
                count = sources.setdefault(source_of(path), [0, 0])
                count[0] += 1
                count[1] += size
        history.append({"archive": name, "time": archive_time(name), "sources": sources})
    return sorted(history, key=lambda entry: entry["time"])


def archive_time(name):
    return calendar.timegm(time.strptime(name[-19:], "%Y-%m-%dT%H:%M:%S"))


def backup(disk):
    """The one place that makes a backup count."""
    start = clock()
    with mounted(disk, wait=7200) as folder:
        approved, approved_clock = take_approval(disk, "coverage"), take_approval(disk, "clock")
        fit, doubts = look_at_pool()
        require_repository(disk, folder)
        good = archives(folder)
        history = last_history(disk, folder, good)
        reference = json.loads(get(disk, "clock", "null"))
        if not reference and good:
            reference = {"time": archive_time(good[-1]), "up": 0, "boot": ""}
        wrong_clock = clock_doubt(reference, start) if reference else None
        drop(disk, "rejected-coverage")
        drop(disk, "rejected-clock")
        # An approved clock is that one clock: it went on from there without a jump.
        if wrong_clock and not (approved_clock and not clock_doubt(approved_clock["seen"], start)):
            put(disk, "rejected-clock", json.dumps({"why": wrong_clock, "seen": start}))
            doubts.append(f"{wrong_clock}; when the clock is right: pool-backup accept-clock {disk}")
        name, coverage, wrong = settled(disk, folder, fit)
        if wrong:
            doubts.append(f"{len(wrong)} files are not safely in it, first: {wrong[0][:200]}")
        # The pool, a folder or the clock can also change under a run.
        doubts += [d for d in look_at_pool()[1] if d not in doubts]
        doubts += [f"{source} has no file in the backup" for source in fit if source not in coverage]
        final = name.removeprefix("pending-")
        if any(other >= final for other in good):
            doubts.append("the disk has a backup from the future")
        doubts += filter(None, [clock_doubt(start, clock())])
        lost = {s: t for s, t in shrunk(baseline(history, start["time"]), coverage).items() if not allowed(approved, s, coverage)}
        if lost and not doubts:
            # Only what was read whole can be accepted as it is.
            put(disk, "rejected-coverage", json.dumps({"why": list(lost.values()), "sources": {s: coverage[s] for s in lost}}))
            doubts.append(f"when the loss is right: pool-backup accept {disk}")
        doubts = [*lost.values(), *doubts]
        if doubts:
            raise Problem(f"not counted as good, and nothing thinned out: {'; '.join(dict.fromkeys(doubts))}")
        # First the data on the disk, then the name that says so.
        flush(folder)
        # Until the disk has the name too and is unmounted, this takes it back.
        put(disk, "promoting", final)
        must("naming the good backup", folder, "rename", f"::{name}", final)
        flush(folder)
    # Here the disk has unmounted, so all of it is written.
    end = clock()
    for entry in history:
        for source in (approved or {}).get("sources", {}):
            entry["sources"].pop(source, None)
    history.append({"archive": final, "time": int(start["time"]), "sources": coverage})
    put(disk, "coverage", json.dumps([entry for entry in history if start["time"] - entry["time"] < 31 * DAY]))
    put(disk, "clock", json.dumps(end))
    stamp(disk, "last-good")
    drop(disk, "promoting")
    log(f"{final} is on the disk after {int(end['up'] - start['up'])} s")


def flush(folder):
    if subprocess.run(["sync", "-f", str(folder)], check=False).returncode != 0:
        raise Problem("the disk did not take the last writes")


def upkeep(disk):
    """Thins out old backups. Only ever called right after a good one."""
    with mounted(disk, wait=7200) as folder:
        require_repository(disk, folder)
        keep = [f"--keep-{unit}={n}" for unit, n in CONFIG["keep"].items()]
        must("thinning out old backups", folder, "prune", "--glob-archives", f"{HOST}-*", *keep)
        must("freeing the space of old backups", folder, "compact")
    stamp(disk, "last-upkeep")


def space(disk):
    """After every run, good or not: backups that did not count go after 14 days,
    on a disk that is almost full all but the newest. Never one that counts."""
    with mounted(disk, wait=7200) as folder:
        require_repository(disk, folder)
        only = ["--glob-archives", f"{PENDING}-*"]
        reference = json.loads(get(disk, "clock", "null"))
        if almost_full(folder):
            set_reserve(folder, "0")
            try:
                must("making room", folder, "prune", *only, "--keep-last=1")
                must("making room", folder, "compact")
            finally:
                set_reserve(folder, CONFIG["reserve"])
        # Age means something only by a clock that a good backup vouches for.
        elif reference and not clock_doubt(reference, clock()):
            must("removing old backups that did not count", folder, "prune", *only, "--keep-within=14d")
            must("freeing their space", folder, "compact")
        low = almost_full(folder)
        room = shutil.disk_usage(folder)
        put(disk, "room", f"{room.used} {room.total}")
    if low:
        raise Problem(f"the disk is almost full, less than {CONFIG['minFreePercent']} % is free")


def almost_full(folder):
    room = shutil.disk_usage(folder)
    return room.free * 100 < room.total * CONFIG["minFreePercent"]


def night(disk):
    """One run of the unit: the backup, the upkeep when it counts, the space always."""
    bad = recorded(disk, "run", lambda: backup(disk)) or recorded(disk, "upkeep", lambda: upkeep(disk))
    # Without the disk there is nothing to clean, and the backup has said so.
    if Path(disks.by_id(CONFIG, CONFIG["disks"][disk]["serial"])).is_block_device():
        bad = recorded(disk, "space", lambda: space(disk)) or bad
        # One cause is one message.
        if get(disk, "problem-space") == get(disk, "problem-run"):
            drop(disk, "problem-space")
    return bad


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
    """A line for borg's pattern file that means this path."""
    if path.isprintable() and path == path.strip():
        return f"+ pf:{path}"
    exact = "".join(c if c.isalnum() and c.isascii() else f"\\U{ord(c):08x}" for c in path)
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
            with open(patterns, "w") as lines:
                for mode, _, path in entries(folder, archive):
                    if mode in "-h" and int.from_bytes(hashlib.blake2s(os.fsencode(path)).digest()[:4]) % parts == part:
                        lines.write(f"{pattern(path)}\n")
                        count += 1
                lines.write("- re:.\n")
            if count:
                read = must(f"reading back part {part + 1} of the data", folder, "extract", "--dry-run", "--list",
                            "--patterns-from", str(patterns), f"::{archive}")
                if read < count:
                    raise Problem(f"only {read} of {count} files of part {part + 1} were read back")
        finally:
            patterns.unlink(missing_ok=True)
    put(disk, "data-part", (part + 1) % parts)
    stamp(disk, "last-data")
    log(f"part {part + 1} of {parts} reads back, {count} files")


def sample(found):
    """A few random files, some of every source, no more bytes than the limit.

    No hard link: Borg gives it no size and would restore the file behind it,
    which can be any size. The file behind it is in the draw itself.
    """
    limit, most = CONFIG["restoreBytes"], CONFIG["restoreFiles"]
    kept, seen = {}, {}
    for mode, size, path in found:
        if mode != "-" or size > limit:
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
        same, moved_on = compare(place, picked, archive_time(archive))
    finally:
        shutil.rmtree(place, ignore_errors=True)
    if same * 2 < len(picked):
        raise Problem(f"the monthly restore could compare only {same} of {len(picked)} files")
    stamp(disk, "last-restore")
    log(f"{same} restored files equal the pool, {total} bytes; {moved_on} changed on the pool since the backup")


def compare(place, picked, taken):
    """Compares restored files with the pool. A difference is excused only when the
    file on the pool was touched after the backup was taken."""
    same, moved_on = 0, 0
    for path in picked:
        source, copy = Path(POOL["mountPoint"], path), place / path
        if not copy.is_file():
            raise Problem(f"the restore did not bring back {path}")
        try:
            equal = subprocess.run(["cmp", "-s", source, copy], check=False).returncode == 0
            touched = source.stat().st_ctime >= taken
        except FileNotFoundError:
            equal, touched = False, True
        if equal:
            same += 1
        elif touched:
            moved_on += 1
        else:
            raise Problem(f"a restored file differs from the one on the pool: {path}")
    return same, moved_on


def check(disk, asked):
    if not get(disk, "last-good"):
        # At night that is the run's own message. By hand it is an answer.
        log(f"pool-backup: {disk}: there is no good backup yet, so nothing was checked")
        return 1 if asked else 0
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
        set_reserve(folder, CONFIG["reserve"])
        config = (folder / "borg" / "config").read_text()
        put(disk, "repository-id", re.search(r"^id = (\w+)$", config, re.M)[1])
        shutil.copyfile(CONFIG["runbook"], folder / "RESTORE.md")
        export_key(disk, folder)
        subprocess.run(["sync", "-f", str(folder)], check=True)
    for old in ("coverage", "clock", "last-good", "last-restore", "promoting", "rejected-coverage", "rejected-clock", "approved-coverage", "approved-clock"):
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


def accept(disk, kind):
    """Allows what the last run was rejected for, and only that, for one run."""
    with locked(disk, wait=0):
        text = get(disk, f"rejected-{kind}")
        if not text:
            raise Problem("the last run was not rejected for that, so there is nothing to accept")
        rejected = json.loads(text)
        put(disk, f"approved-{kind}", json.dumps(rejected | {"at": clock()}))
        drop(disk, f"rejected-{kind}")
    why = rejected["why"] if isinstance(rejected["why"], list) else [rejected["why"]]
    log("Allowed for the next run, within 2 days: " + "; ".join(why))
    log(f"Start it: systemctl start pool-backup-run-{disk}")


def by_hand(disk, args):
    if {"create", "rename", "recreate", "import-tar"} & set(args):
        raise Problem("only a run makes a backup, as only a run proves it")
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
        if moved := get(disk, "unsettled"):
            print(f"  {'files in motion':20}{len(moved.splitlines())}, named in {state(disk, 'unsettled')}")
        for kinds in (*UNITS.values(), ("heat",)):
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
        if isinstance(error, smart.Hot):
            drop(disk, f"running-{kind}")
            raise
        text = str(error) if isinstance(error, Problem) else f"it crashed: {type(error).__name__}: {error}"
        put(disk, f"problem-{kind}", " ".join(text.split()))
        drop(disk, f"running-{kind}")
        log(f"{disk}: {text}")
        return 1
    drop(disk, f"problem-{kind}")
    drop(disk, f"running-{kind}")
    return 0


def cooled(disk, work):
    """Runs a unit's work while it is cool. Heat has a message of its own, so that
    it hides nothing that a check found."""
    try:
        with smart.kept_cool(CONFIG, CONFIG["disks"][disk]["serial"]):
            done = work()
    except smart.Hot as error:
        put(disk, "problem-heat", str(error))
        log(f"{disk}: {error}")
        return 1
    drop(disk, "problem-heat")
    return done


def self_test(disk):
    def work():
        with locked(disk, wait=0):
            smart.long_test(CONFIG, CONFIG["disks"][disk]["serial"], time.sleep)
        log("the long self-test ended without error")

    def end(*_):
        raise Problem("it was stopped before it was done")

    signal.signal(signal.SIGTERM, end)
    try:
        done = recorded(disk, "selftest", work)
    except smart.Hot as error:
        put(disk, "problem-heat", str(error))
        log(f"{disk}: {error}")
        return 1
    drop(disk, "problem-heat")
    return done


def stopped(unit, disk):
    if unit == "selftest" and state(disk, "running-selftest").exists():
        # Whatever killed us did not stop the disk.
        try:
            with disks.hold(CONFIG, CONFIG["disks"][disk]["serial"]) as held:
                left = smart.end_test(held)
        except (Problem, OSError) as error:
            left = f"; {smart.GOES_ON} ({error})"
        put(disk, "problem-selftest", f"it was stopped before it was done{left}")
        return drop(disk, "running-selftest")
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
    if command not in ("run", "check", "stopped", "selftest", "temperatures", "init", "accept", "accept-clock", "borg", "key", "change-passphrase") or not rest:
        sys.exit(__doc__)
    if command == "stopped":
        return stopped(*rest)
    disk, *more = rest
    if unknown := [d for d in (rest if command == "change-passphrase" else [disk]) if d not in CONFIG["disks"]]:
        sys.exit(f"pool-backup: no disk {unknown[0]}; there are {', '.join(CONFIG['disks'])}")
    if command == "run":
        return cooled(disk, lambda: night(disk))
    if command == "check":
        return cooled(disk, lambda: check(disk, more))
    if command == "selftest":
        return self_test(disk)
    if command == "temperatures":
        for name, read, limit in smart.watched(CONFIG, CONFIG["disks"][disk]["serial"]):
            now = read()
            print(f"{name}: {'CANNOT BE READ' if now is None else f'{now:.0f} °C'}, stops over {limit}")
        return 0
    try:
        if command == "init":
            return init(disk)
        if command == "borg":
            return by_hand(disk, more)
        if command == "change-passphrase":
            return change_passphrase(rest)
        if command in ("accept", "accept-clock"):
            return accept(disk, "clock" if command == "accept-clock" else "coverage")
        print(state(disk, "repository-key").read_text())
    except (Problem, FileNotFoundError) as error:
        sys.exit(f"pool-backup: {disk}: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
