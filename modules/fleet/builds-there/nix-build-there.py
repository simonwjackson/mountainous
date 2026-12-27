"""`nix build` for a machine that builds nothing: the build runs on a builder.

Usage: nix-build-there.py CONFIG [ARG...]     ARG: what stands after `nix build`

Without this, Nix brings everything a build needs into this machine's store,
compilers included, and only then hands the build to a builder. Here only the
build's plan (its .drv files) goes there, and only its result comes back, when
the command asks for one:

  1. work out the plan here
  2. choose the builder: one that has room now before one that has a line, then
     the one that has most of the inputs already, then the faster one
  3. send the plan and build there, never more jobs at once than the builder
     takes from the fleet: Nix itself counts jobs per command, so ten agents
     would start thirty. Not in the line of its launcher: a build of a second
     waited four minutes there (2026-12-26). Nix builds run behind everything
     else on a builder anyway.
  4. fetch the result from the builder's signed store

A builder that is off or full: the next one. No builder at all, or a command
this does not understand: the plain `nix build`.
"""

from concurrent.futures import ThreadPoolExecutor
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

# What the plan depends on, and how many words follow.
PLAN = {
    "--impure": 0, "--accept-flake-config": 0, "--no-write-lock-file": 0, "--no-update-lock-file": 0,
    "--refresh": 0, "--expr": 1, "-f": 1, "--file": 1, "-I": 1, "--include": 1, "--inputs-from": 1,
    "--arg": 2, "--argstr": 2, "--override-input": 2,
}
# What only the build or its result knows.
BUILD = {"-L": 0, "--print-build-logs": 0, "-k": 0, "--keep-going": 0, "-v": 0, "--verbose": 0, "--quiet": 0}
RESULT = {"--print-out-paths": 0, "--json": 0, "-o": 1, "--out-link": 1, "--profile": 1}
IDLE_PCT = 50
# ssh's code for "no such machine", also when the connection breaks later.
AWAY = 255
# On the builder. When this end goes, for whatever reason, the build ends too. $0: what is built.
#
# When memory runs out, the kernel ends one process of a build, and a shell around it may go on and finish with a wrong result.
# So whoever reads the build hears of it. The count is that of the whole daemon: it may have been a build beside this one. It
# changes nothing, neither the result nor the exit code.
FOLLOW = r"""
killed() { awk '$1 == "oom_kill" { print $2 }' "/sys/fs/cgroup$(systemctl show nix-daemon -p ControlGroup --value)/memory.events"; } 2>/dev/null
if command -v nix-builder-gate >/dev/null && ! nix-builder-gate status --json | grep -q '"accepting": *true'; then
  echo "nix build: this builder takes no builds now" >&2
  exit 255
fi
# No count, no word: a wrong alarm would be worse than one that is missing.
before=$(killed)
since=$(date +%s)
exec 3<&0
"$@" </dev/null &
build=$!
{ cat <&3 >/dev/null; kill "$build"; } 2>/dev/null &
watch=$!
wait "$build"
code=$?
kill "$watch" 2>/dev/null
if [ "$(killed)" -gt "$before" ] 2>/dev/null; then
  what=$(journalctl -k -q -o cat --since "@$since" 2>/dev/null | sed -n 's/.*oom-kill:.*nix-daemon.*,task=\([^,]*\),.*/\1/p' | sort -u | paste -sd, -)
  echo "nix build: WARNING: memory ran out on $(uname -n), and the kernel ended ${what:-a process} while $0 was built, in this build or one beside it. The result may be wrong even if the build ended well: compare it with nix build --rebuild" >&2
fi
exit "$code"
"""


def split(args):
    """(words for the plan, words for the build, is a result taken), or None: not understood."""
    plan, build, taken = [], [], "--no-link" not in args
    words = iter(args)
    for word in words:
        for known, into in ((PLAN, plan), (BUILD, build), (RESULT, None)):
            if word in known:
                try:
                    group = [word, *(next(words) for _ in range(known[word]))]
                except (StopIteration, RuntimeError):
                    return None
                if into is None:
                    taken = True
                else:
                    into.extend(group)
                break
        else:
            if word == "--no-link":
                continue
            if word.startswith("-"):
                return None
            plan.append(word)
    return plan, build, taken


def split_result(args):
    """The words that say what becomes of the result."""
    words, out = iter(args), []
    for word in words:
        for known in (PLAN, BUILD, RESULT):
            if word in known:
                group = [word, *(next(words) for _ in range(known[word]))]
                if known is RESULT:
                    out.extend(group)
                break
        else:
            if word == "--no-link":
                out.append(word)
    return out


def order(machines, share, emulating=()):
    """The builders' names, the best first. `machines`: name -> what its launcher says; `share`: of the inputs there;
    `emulating`: those that would only emulate this plan. Emulation is many times slower, so any native one comes first."""

    def key(name):
        machine = machines[name]
        waiting = sum(r["state"] == "waiting" for r in machine["runs"])
        used = machine["cpu"]["used_pct"]
        used = 100 if used is None else used
        speed = (machine.get("speed") or {}).get("all") or machine["cpu"]["threads"]
        if used < IDLE_PCT and not waiting:
            return name in emulating, 0, 0, 0, -round(share.get(name, 0), 1), -speed
        return name in emulating, 1, waiting, used // 10, -round(share.get(name, 0), 1), -speed

    return sorted(machines, key=key)


def takes(machine):
    return (
        machine.get("reach", "ok") == "ok"
        and "build" in machine["roles"]
        and machine["accepts"]["on"]
        and machine.get("hot") is None
    )


def needs(paths):
    """The systems and features of a plan: of every .drv in it, since the builder makes them all itself."""
    systems, features = set(), set()
    for path in paths:
        if path.endswith(".drv"):
            with open(path, errors="replace") as file:
                text = file.read()
            found = re.search(r'\],"([a-z0-9_]+-linux)","', text)
            if found:
                systems.add(found.group(1))
    return systems, features


def slots(name, builder, systems):
    """Which slots a plan uses on a builder, and how many there are. A system that it emulates has its own, as in Nix."""
    for system, most in sorted(builder.get("emulates", {}).items()):
        if system in systems:
            return f"{name}-{system}", most
    return name, builder["maxJobs"]


class There:
    def __init__(self, config):
        self.nix = config["nix"]
        self.launcher = config["launcher"]
        self.builders = {b["name"]: b for b in config["builders"]}
        self.answered = []  # those that did, while we chose
        self.systems = set()  # of the plan

    def read(self, *args, **more):
        return subprocess.run(args, capture_output=True, text=True, stdin=subprocess.DEVNULL, **more)

    def ssh(self, name, *words):
        target = self.builders[name]["ssh"]
        return ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3", target, shlex.join(words)]

    def show(self, drvs):
        text = self.read(self.nix, "derivation", "show", *drvs).stdout
        shown = json.loads(text)
        shown = shown.get("derivations", shown)
        full = lambda path: path if path.startswith("/") else "/nix/store/" + path
        return {full(path): value for path, value in shown.items()}, full

    def outputs(self, shown, full):
        return [full(o["path"]) for d in shown.values() for o in d["outputs"].values() if o.get("path")]

    def candidates(self, drvs, shown):
        systems, _ = needs(self.read("nix-store", "-qR", *drvs).stdout.split())
        self.systems = systems
        features = set()
        for d in shown.values():
            env = d.get("env", {})
            attrs = d.get("structuredAttrs") or {}
            features.update(attrs.get("requiredSystemFeatures") or env.get("requiredSystemFeatures", "").split())
        able = [
            n for n, b in self.builders.items() if systems <= set(b["systems"]) and features <= set(b["features"])
        ]
        try:
            said = json.loads(self.read(self.launcher, "place", "status", "--json", timeout=10).stdout)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            # Nobody says who is there: not those that are often away.
            return [n for n in able if not self.builders[n].get("roams")], {}
        machines = {m["machine"]: m for m in said if m["machine"] in able}
        return [n for n in able if n in machines and takes(machines[n])], machines

    def share(self, name, inputs):
        """How much of the inputs the builder has; None: it does not answer."""
        try:
            answer = self.read(*self.ssh(name, "nix-store", "--check-validity", "--print-invalid", *inputs), timeout=10)
        except subprocess.TimeoutExpired:
            return None
        if answer.returncode == AWAY:
            return None
        return 1 - len(answer.stdout.split()) / len(inputs) if inputs else 0

    def choose(self, drvs, shown, full):
        names, machines = self.candidates(drvs, shown)
        emulating = [n for n in names if self.systems & set(self.builders[n].get("emulates", {}))]
        if len(names) < 2 or not machines:
            return sorted(names, key=lambda n: n in emulating)
        needed = [d for value in shown.values() for d in map(full, (value.get("inputs") or {}).get("drvs", {}))]
        inputs = self.outputs(*self.show(needed[:200])) if needed else []
        with ThreadPoolExecutor(len(names)) as pool:
            share = dict(zip(names, pool.map(lambda n: self.share(n, inputs), names)))
        self.answered = [n for n in names if share[n] is not None]
        return order({n: machines[n] for n in self.answered}, share, emulating)

    def build(self, name, drvs, words, jobs):
        target = self.builders[name]["ssh"]
        sent = subprocess.run(
            [self.nix, "copy", "--derivation", "--to", f"ssh-ng://{target}", *drvs],
            stdin=subprocess.DEVNULL, capture_output=True, text=True,
            env={**os.environ, "NIX_SSHOPTS": "-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=10 -o ServerAliveCountMax=3"},
        )
        if sent.returncode:
            print(f"nix build: {name} does not take the plan: {sent.stderr.strip()[-300:]}", file=sys.stderr)
            return AWAY
        # No builders: what comes to this one is built by it. What another one has built, it fetches from there, and
        # builds it itself when that one stops answering. Nix tries five times: with its own 15 s each that took 81 s,
        # with 5 s, as ssh has here, 31 s.
        others = " ".join(self.builders[n]["results"] for n in self.answered if n != name)
        config = f"builders =\nmax-jobs = {jobs}\nextra-experimental-features = nix-command\nfallback = true\nconnect-timeout = 5\nextra-substituters = {others}"
        command = ["env", "NIX_CONFIG=" + config, "nix", "build", *(d + "^*" for d in drvs), "--no-link", *words]
        print(f"nix build: on {name}", file=sys.stderr, flush=True)
        what = ", ".join(d.split("-", 1)[1].removesuffix(".drv") for d in drvs[:3]) + (" and more" if len(drvs) > 3 else "")
        # Its input stays open as long as this process lives.
        return subprocess.Popen(self.ssh(name, "sh", "-c", FOLLOW, what, *command), stdin=subprocess.PIPE).wait()

    def take(self, name):
        """Slots of a builder, as open files, or none: all but one of the free ones, so the next command starts too."""
        folder = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/nix-build-there-{os.getuid()}") / "nix-builders"
        folder.mkdir(parents=True, exist_ok=True)
        free = []
        kind, most = slots(name, self.builders[name], self.systems)
        for slot in range(most):
            file = open(folder / f"{kind}-{slot}", "w")
            try:
                fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                free.append(file)
            except OSError:
                file.close()
        for file in free[max(1, len(free) - 1):]:
            file.close()
        return free[: max(1, len(free) - 1)]


def main():
    with open(sys.argv[1]) as file:
        there = There(json.load(file))
    args = sys.argv[2:]
    plain = lambda *more: os.execv(there.nix, [there.nix, "build", *args, *more])
    sys.stdout.flush()
    words = split(args)
    if words is None:
        plain()
    plan, build, taken = words
    planned = subprocess.run(
        [there.nix, "path-info", "--derivation", *plan],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    drvs = planned.stdout.split()
    # A plan that fails: the plain command says why, in its own words.
    if planned.returncode or not drvs or not all(d.endswith(".drv") for d in drvs):
        plain()
    shown, full = there.show(drvs)
    outputs = there.outputs(shown, full)
    # A file there is not enough: a result that was refused leaves one.
    if outputs and not there.read("nix-store", "--check-validity", *outputs).returncode:
        plain()
    names = there.choose(drvs, shown, full)
    said = False
    while names:
        held = []
        for name in names:
            held = there.take(name)
            if held:
                break
        if not held:
            if not said:
                print("nix build: every builder is full, waiting", file=sys.stderr, flush=True)
            said = True
            time.sleep(1)
            continue
        code = there.build(name, drvs, build, len(held))
        for slot in held:
            slot.close()
        if code == AWAY:
            names.remove(name)
            # The next one must not ask it for results either.
            there.answered = [n for n in there.answered if n != name]
            continue
        if code or not taken:
            sys.exit(code)
        results = there.builders[name]["results"]
        from_there = ["--extra-substituters", results]
        fresh = ["--narinfo-cache-negative-ttl", "0", "--narinfo-cache-positive-ttl", "0"]
        fetched = there.read(there.nix, "copy", "--from", results, *fresh, *outputs)
        if fetched.returncode:
            print(f"nix build: {name}'s result was not taken: {fetched.stderr.strip()[-300:]}", file=sys.stderr, flush=True)
        again = there.read(there.nix, "path-info", "--derivation", *plan).stdout.split()
        if again != drvs:
            print("nix build: files changed during the build; this is the result of those at its start", file=sys.stderr, flush=True)
            how = [w for w in split_result(args)]
            os.execv(there.nix, [there.nix, "build", *(d + "^*" for d in drvs), *how, *from_there])
        plain(*from_there)
    plain()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as error:
        print(f"nix build: the front failed ({type(error).__name__}: {error}); the plain command goes on", file=sys.stderr, flush=True)
        with open(sys.argv[1]) as file:
            nix = json.load(file)["nix"]
        os.execv(nix, [nix, "build", *sys.argv[2:]])
