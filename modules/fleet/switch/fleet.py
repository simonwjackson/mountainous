#!/usr/bin/env python3
"""Change a machine of the fleet, with a way back. docs/operations/fleet-switch.md

  fleet switch MACHINE COMMIT        builds the machine's system from that commit of mountainous (on a builder), brings it there, and switches to it.
                                     The machine goes back by itself, unless this command finds it well from outside and confirms.
  fleet switch MACHINE --system /nix/store/...    the same with a system that is on the machine already, as the one from before
  fleet status MACHINE               the last switch, what runs, what the next start takes
  fleet back MACHINE                 back now, while a switch is not confirmed yet

  --prepare          build, bring and compare only; nothing is changed
  --minutes N        so long the machine waits for the confirmation (10)
  --untried-start    also a system with another kernel, initrd or disk table: its first start is NOT covered by the way back
  --votes-away WHY   also while another vote for the vault is away, for a repair: the vault has no majority until etcd is back here
  --never-restart    the machine does not restart by itself, not as the last way back either. The word of its host file
                     (mountainous.switch.mayRestart) counts also for older systems that do not know it
  --by WORDS         who asks, for the machine's log

Exit code: 0 good, 1 it went back, 2 nothing was changed, 3 a person has to look.

Going back undoes the programs and their settings. It cannot undo what a new version did to its data, a changed disk layout, or what a boot loader
or firmware was told. No system, snapshot or data is ever deleted by this command.
"""

import argparse
import getpass
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = Path(__file__).resolve().parent
NOT_HERE = {
    "fuji": "fuji has a command of its own: forgerie-update (modules/forgerie/update.py)",
    "zao": "zao is not on main-candidate; it is never switched from here",
}
BUILDER = "aka"
STORE = f"http://{BUILDER}.hummingbird-lake.ts.net:5097"  # modules/fleet/builds/build-results.nix
ALWAYS = ["sshd.service", "tailscaled.service"]
SYSTEM = r"/nix/store/[a-z0-9]{32}-nixos-system-[0-9A-Za-z._+-]+"
GOOD, WENT_BACK, UNCHANGED, LOOK = 0, 1, 2, 3


def say(*words):
    print(time.strftime("%-I:%M:%S %p"), *words, flush=True)


def stop(words, code=UNCHANGED):
    say("STOP:", words)
    sys.exit(code)


def local(*argv, timeout, cwd=None):
    try:
        done = subprocess.run(argv, stdout=subprocess.PIPE, text=True, timeout=timeout, cwd=cwd)
    except subprocess.TimeoutExpired:
        stop(f"no answer within {timeout} s: {' '.join(argv)[:120]}")
    if done.returncode:
        stop(f"{' '.join(argv)[:120]} ended with {done.returncode}")
    return (done.stdout or "").strip()


class Machine:
    """One machine, always by its address in the tailnet: so every answer proves the tailnet and ssh too."""

    def __init__(self, name):
        self.name = name
        found = subprocess.run(["tailscale", "ip", "-4", name], capture_output=True, text=True, timeout=20)
        if found.returncode:
            stop(f"{name} is not in the tailnet: {found.stderr.strip()[-200:]}")
        self.address = found.stdout.split()[0]
        half = (HERE / "machine.sh").read_bytes()
        self.script = f"/run/fleet-switch.{hashlib.sha256(half).hexdigest()[:12]}.sh"
        self.half = half
        self.refused = 0.0  # when it last refused our key

    def ssh(self, command, timeout, stdin=None):
        """(exit code, stdout, stderr). 255: not reached. Each call is a connection of its own."""
        argv = ["ssh", "-F", "/dev/null", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3"]
        argv += ["-o", "ControlPath=none", "-o", f"HostKeyAlias={self.name}", f"root@{self.address}", command]
        # sshd shuts out for minutes who is refused more often than every five seconds, and with him all who come from there.
        time.sleep(max(0.0, self.refused + 10 - time.time()))
        given = {"input": stdin} if stdin is not None else {"stdin": subprocess.DEVNULL}
        try:
            done = subprocess.run(argv, capture_output=True, timeout=timeout, **given)
        except subprocess.TimeoutExpired:
            return 255, "", f"no answer within {timeout} s"
        if done.returncode == 255 and b"Permission denied" in done.stderr:
            self.refused = time.time()
        return done.returncode, done.stdout.decode(errors="replace").strip(), done.stderr.decode(errors="replace").strip()

    def send_half(self):
        path = shlex.quote(self.script)
        code, _, err = self.ssh(f"cat >{path}.$$ && mv {path}.$$ {path}", 30, self.half)
        if code:
            stop(f"{self.name} does not take the command: {err[-300:]}")

    def ask(self, *words, timeout=40):
        return self.ssh(f"bash {self.script} {shlex.join(words)}", timeout)

    def must(self, *words, timeout):
        code, out, err = self.ask(*words, timeout=timeout)
        if code:
            stop(f"{self.name}: {(err or out)[-600:]}")
        return out


def built(machine, commit, repo):
    """(the full id, the system), built on a builder. It stays there: the machine fetches it itself."""
    commit = local("git", "-C", repo, "rev-parse", "--verify", commit + "^{commit}", timeout=20)
    if subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", commit, "origin/main-candidate"], stderr=subprocess.DEVNULL).returncode:
        say(f"note: {commit[:12]} is not on main-candidate")
    say(f"builds {machine} at {commit} on {BUILDER}")
    started = time.time()
    # Through the builders' line, and on one whose signed store every machine trusts: the machine fetches it from there.
    with tempfile.TemporaryDirectory(prefix="fleet-") as folder:
        tree = f"{folder}/mountainous"
        local("git", "-C", repo, "worktree", "add", "-q", "--detach", tree, commit, timeout=300)
        try:
            top = f".#nixosConfigurations.{machine}.config.system.build.toplevel"
            place = ["forgerie-launch", "place", "--kind", "job", "--on", BUILDER, "--"]
            out = local(*place, "nix", "build", "--no-link", "--print-out-paths", top, timeout=3 * 3600, cwd=tree)
        finally:
            subprocess.run(["git", "-C", repo, "worktree", "remove", "--force", tree])
    path = next((line for line in reversed(out.split()) if re.fullmatch(SYSTEM, line)), None)
    if not path:
        stop(f"the build names no system: {out[-300:]}")
    say(f"built in {time.time() - started:.0f} s: {path}")
    return commit, path


def store_key(repo, commit):
    """The public key of the builder's store, for a machine that takes no part in the builds. "" when it cannot be read."""
    where = f"{commit if commit != 'none' else 'HEAD'}:modules/hosts/{BUILDER}.nix"
    text = subprocess.run(["git", "-C", repo, "show", where], capture_output=True, text=True).stdout
    found = re.search(r'resultsKey = "([^"]+)"', text)
    return found[1] if found else ""


def host_may_restart(repo, machine):
    """The word of its host file as it is in the repository now: a system from before that setting does not bring it."""
    found = subprocess.run(["git", "-C", repo, "show", f"HEAD:modules/hosts/{machine}.nix"], capture_output=True, text=True)
    if found.returncode:
        say(f"cannot read modules/hosts/{machine}.nix in {repo}: so {machine} is taken for one that must not restart by itself")
        return False
    return not re.search(r"^[^#\n]*\bmayRestart = (lib\.mk\w+ )?false;", found.stdout, re.M)


def bring(machine, system, key):
    """The machine fetches it from the builder. It never passes through the caller's own store."""
    code, out, err = machine.ask("fetch", system, *([STORE, key] if key else []), timeout=3600)
    if out:
        say(out)
    if code:
        stop(f"{machine.name} does not get the system: {err[-400:]}")


def told(machine, system):
    """What that system says it is there for (modules/fleet/switch/switch.nix)."""
    code, out, _ = machine.ssh(f"cat {system}/etc/fleet-switch.json", 30)
    return {"answers": [], "units": [], "mayRestart": True, "patience": 90, **(json.loads(out) if code == 0 else {})}


def silent(address, answers):
    """Of the services that have to answer from outside, those that do not."""
    out = []
    for word in answers:
        # A name of its own in the tailnet, as a proxy has it. Else a port of the machine.
        whole = word if word.startswith("https://") else None
        kind, rest = word.split(":", 1)
        port, _, path = rest.partition("/")
        try:
            if whole or kind == "http":
                try:
                    urllib.request.build_opener(urllib.request.ProxyHandler({})).open(whole or f"http://{address}:{port}/{path}", timeout=8).close()
                except urllib.error.HTTPError as error:
                    if error.code >= 500:  # below, it is there and only refuses this question
                        raise
            else:
                socket.create_connection((address, int(port)), timeout=8).close()
        except (OSError, urllib.error.URLError, ValueError) as error:
            out.append(f"{word} does not answer ({error})")
    return out


class Watch:
    """Well is only: seen well at each look for `calm` seconds, with no service that starts again and again meanwhile."""

    def __init__(self, machine, switch, system, wants, answers=None):
        self.machine, self.switch, self.system, self.wants = machine, switch, system, wants
        self.answers = wants["answers"] if answers is None else answers
        self.restarts, self.lives, self.started = None, {}, set()

    def look(self):
        """(state, what is not well)."""
        code, out, err = self.machine.ask("look", self.switch, *ALWAYS, *self.wants["units"])
        if code == 255:
            return "away", [f"not reached over the tailnet by ssh: {err[-120:]}"]
        if code == 127:  # /run is new
            return "gone", ["the machine has restarted"]
        if code:
            return "gone", [err[-300:]]
        lines = [line.split() for line in out.splitlines()]
        first = {line[0]: line[1] if len(line) > 1 else "" for line in lines if line[0] in ("state", "running", "code")}
        if first["state"] != "trying":
            return first["state"], []
        if not first["code"]:
            return "switching", []
        started = {line[1] for line in lines if line[0] == "started"}
        if started - self.started:
            say("ran before, did not come back by itself, and was started once:", " ".join(sorted(started - self.started)))
        self.started |= started
        bad = [f"{first['running']} runs"] if first["running"] != self.system else []
        bad += [f"{line[1]} failed" for line in lines if line[0] == "failed"]
        bad += [f"{line[1]} ran before and does not run" for line in lines if line[0] == "gone"]
        bad += [f"{line[1]} is {(line + ['not to be asked'])[2]}" for line in lines if line[0] == "unit" and line[2:3] != ["active"]]
        # The id of each start: also for an account's units, which `restarts` does not hold.
        lives = {line[1]: line[3] for line in lines if line[0] == "unit" and len(line) > 3}
        bad += [f"{unit} started again" for unit, life in lives.items() if self.lives.get(unit, life) != life]
        self.lives = lives
        bad += ["the machine's timer is gone: it would not go back by itself" for line in lines if line[0] == "timer"]
        now = {line[1]: int(line[2]) for line in lines if line[0] == "restarts"}
        if self.restarts is not None:
            bad += [f"{unit} started again" for unit, count in now.items() if count > self.restarts.get(unit, 0) and f"{unit} started again" not in bad]
        self.restarts = now
        return "trying", bad + silent(self.machine.address, self.answers)


def watch(watching, end, calm, patience):
    """None when it is well, else (why, whether the machine still waits for a word)."""
    well_since, bad_since, told_last = None, None, None
    while True:
        state, bad = watching.look()
        now = time.time()
        if state in ("gone", "going-back", "back", "left", "alarm"):
            return "; ".join(bad) or f"the machine itself says: {state}", False
        if state != "switching":
            if bad:
                well_since, bad_since = None, bad_since or now
                if bad != told_last:
                    say("not well:", "; ".join(bad))
                    told_last = bad
                # Away is no reason to give up early: nobody could tell the machine.
                if state != "away" and now - bad_since >= patience:
                    return "; ".join(bad), True
            else:
                if well_since is None:
                    well_since = now
                    say(f"it is well; it has to stay so for {calm} s")
                # A service that starts again and again is well between two starts.
                if now - well_since >= calm / 2:
                    bad_since, told_last = None, None
                if now - well_since >= calm:
                    return None
        if now >= end:
            return "; ".join(bad) or "it did not get well in time", state != "away"
        time.sleep(min(3, calm / 3))


def ending(machine, switch, end):
    """How it ended, from the machine itself; waits for it. {} when it cannot be reached."""
    while time.time() < end:
        code, out, _ = machine.ask("status", timeout=300)  # it may put the next start right first
        if code == 0:
            record = dict(line.split(": ", 1) for line in out.splitlines() if ": " in line and not line.startswith("20"))
            if record.get("id") != switch:
                return {"state": "none", "why": "the machine knows nothing of this switch, it was not begun"}
            if record.get("state") not in ("trying", "confirming", "going-back") and "goes back by itself" not in record:
                return record
        elif code != 255:  # /run is new after a start
            machine.ssh(f"cat >{machine.script}", 30, machine.half)
        time.sleep(4)
    return {}


def report_back(machine, switch, answers, end, patience):
    record = ending(machine, switch, end)
    if not record:
        say(f"ALARM: {machine.name} cannot be asked how it ended. It goes back by itself, if it still runs; when it hangs, a person has to restart it: it then starts the system before. fleet status {machine.name}")
        return LOOK
    say(f"{record['state']}: {record['why']}")
    say(f"runs: {record.get('runs')}; starts with: {record.get('starts with')}")
    if record["state"] == "good":
        return GOOD
    if record["state"] == "none":
        return UNCHANGED
    if record["state"] != "back":
        say("this command did not check what runs now; what the machine itself checked stands above")
        return LOOK
    bad = silent(machine.address, answers)
    until = time.time() + patience
    while bad and time.time() < until:
        time.sleep(5)
        bad = silent(machine.address, answers)
    if bad:
        say("ALARM: the system before runs, but", "; ".join(bad))
        return LOOK
    say(f"{machine.name} has the system before again, reached over the tailnet by ssh{''.join(', ' + word for word in answers)}. What a new version did to its data stays")
    return WENT_BACK


def switch(args):
    if args.machine in NOT_HERE:
        stop(NOT_HERE[args.machine])
    if bool(args.commit) == bool(args.system):
        stop("name a commit, or --system")
    repair = " ".join((args.votes_away or "").split())
    if args.votes_away is not None and not re.search(r"\w", repair):
        stop("--votes-away needs words: why it cannot wait")
    if args.system and not re.fullmatch(SYSTEM, args.system):
        stop(f"that is no system: {args.system}")
    machine = Machine(args.machine)
    machine.send_half()
    commit, system = ("none", args.system) if args.system else built(args.machine, args.commit, args.repo)
    bring(machine, system, store_key(args.repo, commit))
    # A system that runs is only there to stay when nobody still tries it.
    already = machine.must("free", system, timeout=400)
    code, before, err = machine.ssh("readlink -f /run/current-system", 30)
    if code:
        stop(f"{args.machine}: {err[-200:]}")
    if already == "already":
        say("it runs that system already, and starts with it")
        return GOOD
    was, wants = told(machine, before), told(machine, system)
    print(machine.must("compare", system, timeout=300))
    say("has to answer from outside:", ", ".join(["ssh over the tailnet", *wants["answers"]]))
    say("has to run:", ", ".join([*ALWAYS, *wants["units"]]))
    for word in sorted({*was["answers"], *was["units"]} - {*wants["answers"], *wants["units"]}):
        say(f"note: the new system does not ask for {word} any more")
    # What the machine has to show again after going back: what it showed before. A system that names nothing yet is asked for
    # what the new one names.
    asked = was["answers"] or wants["answers"]
    already = {word: why for word in dict.fromkeys([*asked, *wants["answers"]]) for why in silent(machine.address, [word])}
    for word, why in already.items():
        say(f"SILENT ALREADY, before the switch: {why}." + (" The new system has to bring it, or the machine goes back" if word in wants["answers"] else ""))
    asked = [word for word in asked if word not in already]
    may = was["mayRestart"] and wants["mayRestart"] and not args.never_restart and host_may_restart(args.repo, args.machine)
    restart = "yes" if may else "no"
    if not may:
        say(f"{args.machine} does not restart by itself: when going back is not enough, a person has to look")
    if args.prepare or repair:
        missing = machine.must("votes_missing", timeout=150)
        if missing and repair:
            say(f"votes for the vault do not answer: {missing}. The vault has NO MAJORITY until etcd is back on {args.machine}. Switched all the same: {repair}")
        elif missing:
            say(f"a switch would be REFUSED now: this machine votes on who holds the vault, and other votes do not answer: {missing}")
    if args.prepare:
        say(f"prepared, nothing changed: fleet switch {args.machine} --system {system}" if args.system else f"prepared, nothing changed: fleet switch {args.machine} {commit}")
        return GOOD
    say("cannot be undone: what a new version does to its data, a disk layout, what firmware or a boot loader is told")

    switch_id = f"{int(time.time())}-{os.urandom(3).hex()}"
    seconds = int(args.minutes * 60)
    patience = wants["patience"] if args.patience is None else args.patience
    # The machine's own, for its units when it goes back: never less than two minutes.
    machines = max(120, was["patience"], wants["patience"])
    end = time.time() + seconds
    # From here on the machine goes back by itself, whatever becomes of this command.
    code, out, err = machine.ask(
        "ask-begin", switch_id, system, str(seconds), restart, "any" if args.untried_start else "same", args.by, commit, str(machines), repair,
        *dict.fromkeys([*ALWAYS, *was["units"], *wants["units"]]), timeout=630
    )
    if out:
        print(out, flush=True)
    if code not in (0, 255):
        stop("another switch begins right now" if "already loaded" in err else err[-600:])
    # 255: the switch may have cut the connection. What the machine says next tells.
    try:
        bad = watch(Watch(machine, switch_id, system, wants), end - min(30, seconds / 6), args.calm, patience)
        if bad is None:
            code, out, err = machine.ask("ask-confirm", switch_id, timeout=630)  # it ends itself after 600
            if code == 0:
                say(f"GOOD: {args.machine} runs {system}, and starts with it. Before: {before}")
                return GOOD
            say("the confirmation did not come through:", (err or out)[-300:])
        else:
            why, waits = bad
            say("NOT GOOD:", why)
            if waits:
                machine.ask("ask-back", switch_id, why.replace("\n", " ")[:300])
    except KeyboardInterrupt:
        say("stopped by hand: it goes back")
        machine.ask("ask-back", switch_id, "stopped by hand")
    # The way back: up to 35 min at the very worst (machine.sh, BACK) and the machine's patience beyond 2 min, and a restart after that.
    return report_back(machine, switch_id, asked, max(time.time(), end) + args.after + machines - 120, max(patience, machines - 120))


def main():
    parser = argparse.ArgumentParser(prog="fleet", usage=__doc__, add_help=False)
    parser.add_argument("what", choices=["switch", "status", "back"])
    parser.add_argument("machine")
    parser.add_argument("commit", nargs="?")
    parser.add_argument("--system")
    parser.add_argument("--prepare", action="store_true")
    parser.add_argument("--minutes", type=float, default=10)
    parser.add_argument("--untried-start", action="store_true")
    parser.add_argument("--never-restart", action="store_true")
    parser.add_argument("--votes-away", metavar="WHY")
    parser.add_argument("--by", default=f"{getpass.getuser()} on {socket.gethostname()}")
    parser.add_argument("--repo", default=os.environ.get("MOUNTAINOUS") or str(HERE.parents[2]), help=argparse.SUPPRESS)
    # For the tests: seconds it has to stay well, seconds until not well counts, seconds to wait for the way back.
    parser.add_argument("--calm", type=float, default=60, help=argparse.SUPPRESS)
    parser.add_argument("--patience", type=float, help=argparse.SUPPRESS)
    parser.add_argument("--after", type=float, default=2340, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z0-9-]+", args.machine):
        stop("that is no machine's name")
    if args.what == "switch":
        return switch(args)
    machine = Machine(args.machine)
    machine.send_half()
    if args.what == "status":
        print(machine.must("status", timeout=300))
        return GOOD
    machine.must("ask-back", "any", f"asked for by {args.by}", timeout=60)
    say("it goes back: fleet status", args.machine)
    return GOOD


if __name__ == "__main__":
    sys.exit(main())
