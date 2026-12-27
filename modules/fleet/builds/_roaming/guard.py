"""Hold the agents' builds on a builder that roams while its battery is too hot.

Usage: guard.py CGROUP COMMAND...

CGROUP is the one of the agents' own Nix daemon (nix-agents.service). With
`use-cgroups`, Nix gives each build a group of its own in it, nix-build-uid-N,
beside the daemon's. Only those stand still: the daemon answers on, and the
owner's own Nix is another daemon.

COMMAND is `forgerie-launch condition running --json`, asked as the owner. It has
the rule, with its limit, its wait and its way back (forgerie-rs,
docs/condition.md). One line comes back, and the exit code says the same:

    0, version 1, "everything"    go on. Nothing else thaws.
    1, version 1, "nothing"       stand still, as long as that lasts
    2, version 1, "unknown"       leave it as it is
    all else                      no answer: stand still. After GIVE_UP seconds
                                  without one the builds end, since nobody would
                                  thaw them; who sent them builds elsewhere.

It asks only while a build is there. The daemon needs this program (BindsTo): when
it is gone or hangs, the daemon and its builds end. With nobody connected for
IDLE seconds it ends itself, and the daemon with it; the socket stays and starts
both again. ExecStopPost thaws what is left.

When the kernel has ended a process of a build for memory, it ends itself too:
that daemon signs nothing any more (judge.sh), so its builds are for nothing.
"""

import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time

EVERY = float(os.environ.get("GUARD_EVERY", 5))
LIMIT = float(os.environ.get("GUARD_LIMIT", 10))
GIVE_UP = float(os.environ.get("GUARD_GIVE_UP", 300))
IDLE = float(os.environ.get("GUARD_IDLE", 120))
STOP = Path(os.environ.get("GUARD_STOP", "/run/nix-builder-gate/stop"))


def understand(code, text):
    """One of go, still, leave, or None for no answer."""
    try:
        said = json.loads(text)
        if said["version"] != 1:
            return None
        return {(0, "everything"): "go", (1, "nothing"): "still", (2, "unknown"): "leave"}.get((code, said["amount"]))
    except (ValueError, KeyError, TypeError):
        return None


def ask(command):
    """Its answer, or None. While it waits it says each second that it lives: a slow answer is no hanging guard."""
    try:
        child = subprocess.Popen(
            command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True
        )
    except OSError:
        return None
    until = time.monotonic() + LIMIT
    while True:
        try:
            said = child.communicate(timeout=1)[0]
            return understand(child.returncode, said.decode(errors="replace"))
        except subprocess.TimeoutExpired:
            notify("WATCHDOG=1")
        if time.monotonic() > until:
            # With what it started. One that the kernel holds stays; nobody waits for it.
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except OSError:
                pass
            return None


def processes(folder):
    """The processes in a group and in those below it."""
    count = 0
    for path in [folder / "cgroup.procs", *folder.glob("**/cgroup.procs")]:
        try:
            count += len(path.read_text().split())
        except OSError:
            pass
    return count


def killed(cgroup):
    """How many processes the kernel ended there for memory, since this daemon began."""
    try:
        lines = (cgroup / "memory.events").read_text().splitlines()
        return next(int(line.split()[1]) for line in lines if line.startswith("oom_kill "))
    except (OSError, StopIteration):
        # No daemon yet, or no more.
        return 0


def builds(cgroup):
    return [b for b in cgroup.glob("nix-build-*") if processes(b)]


def put(build, file, value):
    try:
        if file == "cgroup.freeze" and (build / file).read_text().strip() == value:
            return False
        (build / file).write_text(value)
        return True
    except OSError:
        # It ended meanwhile.
        return False


class Guard:
    def __init__(self, cgroup, command, clock=time.monotonic):
        self.cgroup, self.command, self.clock = cgroup, command, clock
        self.silent = None  # since when nobody answers

    def look(self):
        """One look at the builds there are. Returns what was done, for the log."""
        there = builds(self.cgroup)
        if not there:
            self.silent = None
            return None
        said = ask(self.command)
        self.silent = None if said else self.silent or self.clock()
        if self.silent is not None and self.clock() - self.silent >= GIVE_UP:
            # They stand still since the first look without an answer, so none of their processes sees another one die.
            for build in there:
                put(build, "cgroup.kill", "1")
            return f"no answer for {GIVE_UP:.0f} s: {len(there)} builds end"
        if said == "leave":
            return None
        still = said != "go"
        changed = [put(build, "cgroup.freeze", "1" if still else "0") for build in there]
        if not any(changed):
            return None
        why = {"go": "go on", "still": "stand still: the battery is too hot"}.get(said, "stand still: no answer whether the battery is too hot")
        return f"{sum(changed)} builds {why}"


def thaw(cgroup):
    for build in cgroup.glob("nix-build-*"):
        put(build, "cgroup.freeze", "0")


def end(cgroup):
    """All of it, now. First who could take a result, each group in one go by the kernel; then the builds."""
    put(cgroup / "nix-daemon", "cgroup.kill", "1")
    until = time.monotonic() + 2
    while processes(cgroup / "nix-daemon") and time.monotonic() < until:
        time.sleep(0.01)
    for build in cgroup.glob("nix-build-*"):
        put(build, "cgroup.kill", "1")


def notify(text):
    address = os.environ.get("NOTIFY_SOCKET")
    if address:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as out:
            out.connect("\0" + address[1:] if address[0] == "@" else address)
            out.sendall(text.encode())


def main():
    cgroup = Path(sys.argv[1])
    if sys.argv[2:] == ["--thaw"]:
        return thaw(cgroup)
    if sys.argv[2:] == ["--end"]:
        return end(cgroup)
    guard = Guard(cgroup, sys.argv[2:])
    STOP.unlink(missing_ok=True)
    busy = time.monotonic()
    notify("READY=1")
    while True:
        notify("WATCHDOG=1")
        done = guard.look()
        if done:
            print(done, flush=True)
        if STOP.exists():
            STOP.unlink(missing_ok=True)
            print("somebody stops the builds", flush=True)
            return None
        if killed(cgroup):
            print("the memory was full: this daemon and its builds end", flush=True)
            return None
        # The daemon itself is one process; each connection is another.
        if processes(cgroup) > 1:
            busy = time.monotonic()
        elif time.monotonic() - busy > IDLE:
            return None
        time.sleep(EVERY)


if __name__ == "__main__":
    main()
