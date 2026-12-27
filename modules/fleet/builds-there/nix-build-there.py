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

A device that roams signs only what it has judged itself, since its memory is
small and the kernel may have ended a part of the build. What it calls done and
has not signed does not count, and a builder that stays where it is builds it.

A builder that is off or full: the next one. No builder at all, or a command
this does not understand: the plain `nix build`.
"""

from concurrent.futures import ThreadPoolExecutor
import ctypes
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import signal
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
# A device that roams: a failure there is no verdict yet. One builder that stays where it is has the last word.
LET_ANOTHER = -1
# On the builder. When this end goes, for whatever reason, the build ends too.
FOLLOW = """
if command -v nix-builder-gate >/dev/null && ! nix-builder-gate status --json | grep -q '"accepting": *true'; then
  echo "nix build: this builder takes no builds now" >&2
  exit 255
fi
exec 3<&0
"$@" </dev/null &
build=$!
{ cat <&3 >/dev/null; kill "$build"; } 2>/dev/null &
watch=$!
wait "$build"
code=$?
kill "$watch" 2>/dev/null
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


# What no other machine would do better, in Nix's own words. Its lines begin so; those of a build have "name> " or "       > "
# before them. A builder that failed is not among them, nor an output that is missing: on a small device the kernel may have
# ended its compiler for memory, or the disk was full.
FINAL = re.compile(
    rb"^(?:error: |       (?=[A-Za-z]))[^>\n]*"
    rb"(?:hash mismatch in fixed-output|is not allowed to refer to|bytes of log output)",
    re.M,
)
COLOURS = re.compile(rb"\x1b\[[0-9;]*m")
SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3"]


def dies_with_us():
    """In a child, before it becomes another program: it ends when this process does, for whatever reason."""
    ctypes.CDLL(None).prctl(1, signal.SIGKILL)  # PR_SET_PDEATHSIG


def passed_on(child):
    """Hands on what a build says. Its exit code, and whether its failure is the same on every machine."""
    final, last = False, b""
    while text := child.stderr.read1(65536):
        sys.stderr.buffer.write(text)
        sys.stderr.buffer.flush()
        # Whole lines: a word may come in two pieces.
        *lines, last = (last + text).split(b"\n")
        final = final or FINAL.search(COLOURS.sub(b"", b"\n".join(lines))) is not None
    return child.wait(), final or FINAL.search(COLOURS.sub(b"", last)) is not None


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
        return ["ssh", *SSH_OPTIONS, target, shlex.join(words)]

    def store(self, name):
        return f"ssh-ng://{self.builders[name]['ssh']}"

    def environment(self, config=""):
        return {**os.environ, "NIX_SSHOPTS": " ".join(SSH_OPTIONS), **({"NIX_CONFIG": config} if config else {})}

    def lets_in(self, name):
        """Whether a builder that roams takes builds now. Its door answers to Nix alone, and asks its gate each time."""
        try:
            answer = self.read(self.nix, "store", "info", "--store", self.store(name), env=self.environment(), timeout=15)
        except subprocess.TimeoutExpired:
            return False
        return answer.returncode == 0

    def signed(self, name, outputs):
        """Whether a builder that roams vouches for these results. No answer is a no."""
        words = [self.nix, "path-info", "--json", "--store", self.store(name), *outputs]
        try:
            said = json.loads(self.read(*words, env=self.environment(), timeout=60).stdout)
            found = said if isinstance(said, list) else said.values()
            return len(found) == len(set(outputs)) and all(p and (p.get("signatures") or p.get("ca")) for p in found)
        except (OSError, ValueError, AttributeError, subprocess.TimeoutExpired):
            return False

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
        if self.builders[name].get("roams"):
            return 0 if self.lets_in(name) else None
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
        sent = self.read(self.nix, "copy", "--derivation", "--to", self.store(name), *drvs, env=self.environment())
        if sent.returncode:
            print(f"nix build: {name} does not take the plan: {sent.stderr.strip()[-300:]}", file=sys.stderr)
            return AWAY
        # No builders: what comes to this one is built by it. What another one has built, it fetches from there, and
        # builds it itself when that one stops answering. Nix tries five times: with its own 15 s each that took 81 s,
        # with 5 s, as ssh has here, 31 s.
        others = " ".join(self.builders[n]["results"] for n in self.answered if n != name and not self.builders[n].get("roams"))
        config = f"builders =\nmax-jobs = {jobs}\nextra-experimental-features = nix-command\nfallback = true\nconnect-timeout = 5\nextra-substituters = {others}"
        plan = [*(d + "^*" for d in drvs), "--no-link", *words]
        command = ["env", "NIX_CONFIG=" + config, "nix", "build", *plan]
        print(f"nix build: on {name}", file=sys.stderr, flush=True)
        if self.builders[name].get("roams"):
            # Its door takes no command, only Nix's protocol. So Nix runs here, and builds in that store. Nix sends no
            # options along: the limits and the other stores are the door's.
            there = [self.nix, "build", "--store", self.store(name), "--eval-store", "auto", *plan]
            child = subprocess.Popen(there, stdin=subprocess.DEVNULL, stderr=subprocess.PIPE, env=self.environment(), preexec_fn=dies_with_us)
            code, final = passed_on(child)
            if code and not final:
                print(f"nix build: it did not end well on {name}", file=sys.stderr, flush=True)
                return LET_ANOTHER
            return code
        # Its input stays open as long as this process lives.
        return subprocess.Popen(self.ssh(name, "sh", "-c", FOLLOW, "sh", *command), stdin=subprocess.PIPE).wait()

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
        roams = there.builders[name].get("roams")
        if roams and code == 0 and outputs:
            why = None
            if not there.signed(name, outputs):
                why = f"{name} does not vouch for its result"
            elif taken:
                fetched = there.read(there.nix, "copy", "--from", there.store(name), *outputs, env=there.environment())
                if fetched.returncode:
                    why = f"{name}'s result was not taken: {fetched.stderr.strip()[-300:]}"
            if why:
                print(f"nix build: {why}", file=sys.stderr, flush=True)
                code = LET_ANOTHER
        if code == LET_ANOTHER:
            code = AWAY
            names = [n for n in names if n == name or not there.builders[n].get("roams")]
        if code == AWAY:
            names.remove(name)
            # The next one must not ask it for results either.
            there.answered = [n for n in there.answered if n != name]
            continue
        if code or not taken:
            sys.exit(code)
        from_there = []
        if not roams:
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
