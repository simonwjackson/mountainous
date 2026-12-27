"""A Nix build counts whole or not at all.

When memory runs out, the kernel ends one process of a build, and the shell around it goes on: `if tool; then yes; else NO`
then makes the wrong thing with exit code 0. memory.oom.group does not help: the kernel ends the one first and the others 5 ms
later, enough for a shell to finish (seen in a virtual machine, 2026-12-26). So the result of such a build is refused.

    whole.py before DRV      `pre-build-hook`: writes a note
    whole.py after           `post-build-hook`: compares, takes the note away
    whole.py sweep           when the daemon starts: judges notes whose build is gone

A kill belongs to this daemon when it is counted in the daemon's own group (memory.events counts for the groups below, and
before the process is ended). Kills elsewhere on the machine are not in it. Two builds of one daemon cannot be told apart: a
kill in one refuses the other too, and that one is built again.

What it refuses it marks as invalid, as Nix does before it deletes a path: one row in its database. The files stay, so nobody
who has them open loses them; the next build or clean-up takes them away. It marks only what this build registered: never a
path that was valid when the build began (`nix build --rebuild` hands over those), never one that is not newer than the note.

Without a note nothing is checked: a build on another machine (its own daemon checks it) and one without a sandbox have none.

A result is valid a moment before `after` runs. When that is ended, or the asker leaves just then, the note stays. The next
build of this daemon, or the daemon's next start, sees that its process is gone and judges by the kernel's log, which has the
time of each kill; after a restart of the machine it refuses without asking, since the end of that log may be lost. Between
the two the result is there to be used; that is the gap which is left.
"""

import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import time

NOTES = Path(os.environ.get("WHOLE_NOTES", "/var/lib/nix-whole-builds"))
DATABASE = os.environ.get("WHOLE_DATABASE", "/nix/var/nix/db/db.sqlite")
CGROUPS = Path("/sys/fs/cgroup")
KILLED = "the kernel ended a process for memory while it was built"


def group():
    """The daemon's own group, from the root of the groups."""
    name = os.environ.get("WHOLE_GROUP") or Path("/proc/self/cgroup").read_text().strip().split("::", 1)[1]
    # With use-cgroups the daemon sits in a group beside those of its builds.
    return name.removesuffix("/nix-daemon")


def kills(name):
    """How many processes the kernel has ended in it for memory; None when it does not say."""
    try:
        for line in (CGROUPS / name.lstrip("/") / "memory.events").read_text().splitlines():
            if line.startswith("oom_kill "):
                return int(line.split()[1])
    except (OSError, ValueError):
        pass
    return None


def started(pid):
    """When a process began, in ticks: a number is given again, the pair is not. None: it is gone."""
    try:
        return int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[19])
    except (OSError, ValueError, IndexError):
        return None


def database(mode):
    db = sqlite3.connect(f"file:{DATABASE}?mode={mode}", uri=True, timeout=60)
    db.execute("pragma foreign_keys = on")
    return db


def registered(paths):
    """Path -> when it was registered, for those that are valid."""
    with database("ro") as db:
        found = [db.execute("select path, registrationTime from ValidPaths where path = ?", (p,)).fetchone() for p in paths]
    return dict(f for f in found if f)


def outputs(drv):
    with database("ro") as db:
        rows = db.execute(
            "select o.path from DerivationOutputs o join ValidPaths v on v.id = o.drv where v.path = ?", (drv,)
        ).fetchall()
    return [path for (path,) in rows]


def refuse(note, paths, why):
    """Marks as invalid what this build registered. True when nothing wrong is left."""
    clean = True
    for path, at in registered(paths).items():
        if path in note["valid"] or at < note["at"] - 1:
            say(f"{path} was there before this build and stays")
            continue
        try:
            with database("rw") as db:
                db.execute("delete from ValidPaths where path = ? and registrationTime = ?", (path, at))
            say(f"{path} does not count: {why}")
        except sqlite3.IntegrityError:
            clean = False
            say(f"{path} is wrong ({why}), and something was built on it already: nix-store --query --referrers {path}")
        except sqlite3.Error as error:
            clean = False
            say(f"{path} is wrong ({why}), and Nix's database does not take that: {error}")
    return clean


def say(text):
    print(text, file=sys.stderr, flush=True)


def folder(name):
    # Each daemon of a machine has its own.
    return NOTES / name.strip("/").replace("/", "-")


def logged(name, since, until):
    """Whether the kernel's log of this boot has a kill in this group in that time; None when there is no log."""
    try:
        text = subprocess.run(
            ["journalctl", "-k", "-q", "--no-pager", "-o", "short-unix", f"--since=@{int(since)}", f"--until=@{int(until) + 1}"],
            capture_output=True, text=True, timeout=30, check=True,
        ).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    mine = (f"task_memcg={name},", f"task_memcg={name}/")
    return any("oom-kill:" in line and any(m in line for m in mine) for line in text.splitlines())


def sweep(name):
    """Judges the notes whose build is gone: it failed, or nobody has looked at its result."""
    here = folder(name)
    for path in here.glob("*.drv") if here.is_dir() else ():
        try:
            note = json.loads(path.read_text())
            if started(note["pid"]) == note["started"]:
                continue
            new = {p: at for p, at in registered(note["outputs"]).items() if p not in note["valid"] and at >= note["at"] - 1}
        except (OSError, ValueError, KeyError, TypeError):
            # Half written: its build had not begun.
            path.unlink(missing_ok=True)
            continue
        if new:
            if note["boot"] != boot():
                # The end of a log is lost with the power, so no kill in it proves nothing.
                why = "the machine stopped before anybody had looked at it"
            else:
                seen = logged(name, note["at"], max(new.values()))
                if seen is None:
                    seen = kills(name) != note["kills"]
                why = KILLED if seen else None
            if why and not refuse(note, list(new), why):
                # It stays, and so does the note: the next look says it again.
                continue
        path.unlink(missing_ok=True)


def boot():
    return Path("/proc/sys/kernel/random/boot_id").read_text().strip()


def before(name, drv):
    try:
        sweep(name)
    except (OSError, sqlite3.Error) as error:
        say(f"earlier builds are not judged: {error}")
    made = outputs(drv)
    note = {
        "kills": kills(name), "at": int(time.time()), "boot": boot(), "outputs": made, "valid": list(registered(made)),
        "pid": os.getppid(), "started": started(os.getppid()),
    }
    here = folder(name)
    here.mkdir(parents=True, exist_ok=True)
    new = here / f".{os.getpid()}"
    new.write_text(json.dumps(note))
    new.replace(here / Path(drv).name)


def after(name, drv, paths):
    path = folder(name) / Path(drv).name
    try:
        note = json.loads(path.read_text())
    except (OSError, ValueError):
        return 0
    if note["pid"] != os.getppid() or note["started"] != started(os.getppid()):
        # Another build's.
        return 0
    now = kills(name)
    if now is not None and now != note["kills"]:
        # What it could not take back keeps its note, so that the next look says it again.
        if refuse(note, paths, KILLED):
            path.unlink(missing_ok=True)
        return 1
    path.unlink(missing_ok=True)
    return 0


def main():
    # Memory is short just then: not this one.
    try:
        Path("/proc/self/oom_score_adj").write_text("-1000")
    except OSError:
        pass
    name = group()
    if sys.argv[1] == "before":
        before(name, sys.argv[2])
    elif sys.argv[1] == "after":
        return after(name, os.environ["DRV_PATH"], os.environ["OUT_PATHS"].split())
    elif sys.argv[1] == "sweep":
        sweep(name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
