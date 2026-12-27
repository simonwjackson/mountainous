"""Tell Simon when a Nix build ended well although the kernel had ended one of its processes for memory.

Usage: build-kills.py GROUP STATE NOTIFY...      GROUP: that of nix-daemon; NOTIFY gets a title and a text as its last two words

When memory runs out, the kernel ends one process of a build, and a shell around it may go on and finish with a wrong result:
`if tool; then yes; else NO`. Nothing here stops that (docs/decisions/build-federation.md). Who reads the build is told by the
front (builds-there); this is for the others. It follows the kernel's messages. At a kill in GROUP it asks the processes of the
same build user what they build, waits until that user has none left, and looks whether the result counts. A build that failed
is no case: whoever wanted it knows. One message for each build.

The last place in the journal is kept in STATE, and so is a message that could not be sent.
"""

import json
import os
from pathlib import Path
import re
import socket
import sqlite3
import subprocess
import sys
import time

DATABASE = "file:/nix/var/nix/db/db.sqlite?mode=ro"
KILL = re.compile(r"^oom-kill:.*task_memcg=(?P<group>[^,]+),task=(?P<task>.*),pid=\d+,uid=(?P<uid>\d+)$")


def outputs_of(uid):
    """What the processes of a build user build: their `out`, `dev` and the like. And whether there are any."""
    found, alive = set(), False
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if proc.stat().st_uid != uid:
                continue
            alive = True
            env = dict(e.split("=", 1) for e in (proc / "environ").read_text(errors="replace").split("\0") if "=" in e)
            names = env.get("outputs", "out").split()
            found.update(env[n] for n in names if env.get(n, "").startswith("/nix/store/"))
        except OSError:
            # It ended meanwhile.
            pass
    return found, alive


def registered(since, until):
    """What was built here and counts since then: path -> derivation."""
    with sqlite3.connect(DATABASE, uri=True) as db:
        rows = db.execute(
            "select path, coalesce(deriver, '') from ValidPaths where ultimate = 1 and registrationTime between ? and ?",
            (int(since) - 1, int(until)),
        )
        return dict(rows.fetchall())


def begun_before(drv, at):
    """Whether a derivation was at work at that time: Nix opens its log at the start."""
    name = os.path.basename(drv)
    for ending in (".bz2", ""):
        log = f"/nix/var/log/nix/drvs/{name[:2]}/{name[2:]}{ending}"
        born = subprocess.run(["stat", "--format", "%W", log], capture_output=True, text=True).stdout.strip()
        if born:
            return int(born) <= at + 1
    return False


def case(kill, at):
    """Follows one build to its end. (title, text), or None when it failed."""
    uid, task = int(kill["uid"]), kill["task"]
    looked = time.time()
    paths, alive = outputs_of(uid)
    while alive:
        time.sleep(0.5)
        more, alive = outputs_of(uid)
        paths |= more
    # Nix looks at the output, moves it and writes it down after the last process.
    good = {}
    for _ in range(20 if paths else 4):
        time.sleep(1)
        if paths:
            good = {p: d for p, d in registered(at, time.time()).items() if p in paths}
        else:
            # Its shell was gone before anybody could ask, so it ended within a moment. When this was not running at that time,
            # nobody knows how long it went on.
            until = looked + 3 if looked - at < 5 else time.time()
            good = {p: d for p, d in registered(at, until).items() if begun_before(d, at)}
        if good:
            break
    if not good:
        return None
    host = socket.gethostname()
    names = ", ".join(sorted({p.split("-", 1)[1] for p in good}))
    drvs = sorted({d for d in good.values() if d})
    text = f"Memory ran out on {host} while {names} was built, and the kernel ended {task}. The build still ended well."
    if not paths:
        text += " Which build it was could not be seen; it is one that was at work then and ended after it."
    if drvs:
        text += f" To compare it with a new build, on {host}: " + "; ".join(f"nix build --rebuild '{d}^*'" for d in drvs[:3])
    return f"A Nix build may be wrong: {names}"[:200], text


def write(path, text):
    new = path.with_suffix(".new")
    new.write_text(text)
    new.replace(path)


def send(state, notify):
    """Sends what is written down. What does not go out stays for the next start."""
    unsent = state / "unsent.json"
    waiting = json.loads(unsent.read_text()) if unsent.exists() else []
    while waiting:
        title, text = waiting[0]
        print(f"{title}. {text}", flush=True)
        if subprocess.run([*notify, title, text], timeout=60).returncode:
            raise SystemExit("a message was not sent; it goes out at the next start")
        waiting.pop(0)
        write(unsent, json.dumps(waiting))


def main():
    group, state, notify = sys.argv[1], Path(sys.argv[2]), sys.argv[3:]
    send(state, notify)
    place = state / "cursor"
    # From the last place on, also over a restart of the machine; the first time from now.
    since = ["--after-cursor", place.read_text().strip()] if place.exists() else ["--lines", "0"]
    # The word in the match keeps all other messages of the kernel away.
    command = ["journalctl", "--follow", "--output", "json", "--grep", "^oom-kill:", *since, "_TRANSPORT=kernel"]
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as journal:
        for line in journal.stdout:
            entry = json.loads(line)
            kill = KILL.match(str(entry.get("MESSAGE", "")))
            if kill and (kill["group"] == group or kill["group"].startswith(group + "/")):
                message = case(kill, int(entry["__REALTIME_TIMESTAMP"]) / 1e6)
                print(f"{kill['task']} of build user {kill['uid']}: {'the build ended well' if message else 'the build failed'}", flush=True)
                if message:
                    unsent = state / "unsent.json"
                    write(unsent, json.dumps([*(json.loads(unsent.read_text()) if unsent.exists() else []), message]))
            # First written down, then the place, then sent: so nothing is lost, and nothing said twice.
            write(place, entry["__CURSOR"])
            send(state, notify)
    raise SystemExit("journalctl ended")


if __name__ == "__main__":
    os.umask(0o077)
    main()
