"""Decide whether this machine accepts a Nix remote build right now.

A builder's SSH key entry runs `nix-builder-gate serve` instead of the Nix
daemon. `serve` checks the rules below. If they pass, it records the session
and replaces itself with the Nix daemon (see SERVE). If they fail, it refuses,
the client's Nix sees a failed connection, and Nix tries the next builder.

A builder builds the work it receives itself. Its own nix.conf lists the other
builders, and Nix offers every derivation to its build hook before it builds
locally, so a received build went on to the next builder. Fuji and Yari
passed one derivation back and forth: Zao sent log-0.4.34 to Fuji, Fuji sent
it to Yari, Yari sent it back to Fuji, and Fuji's second build waited for the
output lock its first build held, for 11 hours (2026-12-02). `--process-ops`
makes this daemon handle the session itself and reach the local daemon as an
ordinary client, so `builders = ""` applies to the builds it asks for (the
daemon accepts an empty builders list from any client). The builder's own
builds still use the federation.

The daemon runs behind nix-daemon-relay.py, which keeps it and the local
daemon from waiting for each other while a path comes in.

Rules (mode "home", used by a laptop):
  - at home (the default route's gateway has a MAC from homeMacs) and on
    mains power: accept by default;
  - away, on battery, or with no default route: refuse by default;
  - the switch of this machine ("on" or "off" by hand) wins over the default.
There is one switch for all builds, and the launcher (forgerie-rs) keeps it:
`set` asks the launcher to change it, and the gate reads what it says. It stays
until somebody changes it. The gate had one of its own until 2026-12-26, which
was forgotten at another router; carry_over() takes the last of it along.
Mode "always" accepts every session, unless the switch says "off". A switch file
that is there but makes no sense counts as "off".

Side by side: the rules above decide. After `serve` has decided, the launcher's
command `condition` is told, and writes a line where the common rule of
forgerie-rs (docs/condition.md there) would have answered differently:
`forgerie-launch condition differences` shows them. It runs on its own, and no
failure of it reaches the session. "rule" in the configuration says which of the
two decides: "own" (these rules) or "condition". Then no answer is a no.
"compare": false writes nothing down.

Commands:
  serve              gate one SSH session (used by authorized_keys)
  status [--json]    print the decision and why
  set on|off|default change the machine's switch, through the launcher
  stop               end the remote builds running now
  refresh            rewrite the state file, and carry an old choice over
"""

import json
import os
import pwd
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

CONFIG = Path(os.environ.get("NIX_BUILDER_GATE_CONFIG", "/etc/nix-builder-gate.json"))
STATE_DIR = Path(os.environ.get("NIX_BUILDER_GATE_STATE", "/var/lib/nix-builder-gate"))
RUN_DIR = Path(os.environ.get("NIX_BUILDER_GATE_RUN", "/run/nix-builder-gate"))
POWER = Path(os.environ.get("NIX_BUILDER_GATE_POWER", "/sys/class/power_supply"))
PROC = Path(os.environ.get("NIX_BUILDER_GATE_PROC", "/proc"))
# Not $HOME: who starts the gate may have left that of root.
HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
CONDITION = os.environ.get("NIX_BUILDER_GATE_CONDITION", str(HOME / ".local/bin/forgerie-launch"))
SWITCH = Path(
    os.environ.get("NIX_BUILDER_GATE_SWITCH", HOME / ".local/state/forgerie-launch/switch.json")
)
DAEMON = os.environ.get("NIX_BUILDER_GATE_DAEMON", "nix")
RELAY = Path(__file__).with_name("nix-daemon-relay.py")
SERVE = [
    "--extra-experimental-features", "mounted-ssh-store",  # for --process-ops
    "daemon", "--stdio", "--process-ops",
    "--option", "builders", "",
]


def log(message):
    print(f"nix-builder-gate: {message}", file=sys.stderr, flush=True)


def config():
    try:
        value = json.loads(CONFIG.read_text())
    except (OSError, ValueError):
        return {"mode": "always"}
    value.setdefault("mode", "always")
    value["homeMacs"] = [m.lower() for m in value.get("homeMacs", [])]
    return value


def run(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def gateway_mac():
    """The MAC of the default route's gateway, or None without a route."""
    routes = []
    for line in run(["ip", "-4", "route", "show", "default"]).splitlines():
        fields = line.split()
        if "via" not in fields or "dev" not in fields:
            continue
        metric = int(fields[fields.index("metric") + 1]) if "metric" in fields else 0
        routes.append((metric, fields[fields.index("via") + 1], fields[fields.index("dev") + 1]))
    if not routes:
        return None
    _, gateway, device = min(routes)
    for attempt in range(2):
        fields = run(["ip", "neigh", "show", gateway, "dev", device]).split()
        if "lladdr" in fields:
            return fields[fields.index("lladdr") + 1].lower()
        if attempt == 0:
            # No ARP entry yet: one ping makes the kernel resolve it.
            run(["ping", "-c", "1", "-W", "1", gateway])
    return ""


def on_mains():
    """True on mains power, and on machines that have no mains supply to report."""
    supplies = list(POWER.glob("*")) if POWER.is_dir() else []
    mains = [s for s in supplies if (s / "type").is_file() and (s / "type").read_text().strip() == "Mains"]
    if not mains:
        return True
    return any((s / "online").is_file() and (s / "online").read_text().strip() == "1" for s in mains)


def load_choice():
    try:
        value = json.loads((STATE_DIR / "choice.json").read_text())
    except (OSError, ValueError):
        return None
    if value.get("choice") not in ("on", "off"):
        return None
    return value


def launcher(*words, limit=10):
    """Run the launcher's command. Its exit code and output, or None when it gives no answer in time."""
    try:
        done = subprocess.run([CONDITION, *words], capture_output=True, text=True, timeout=limit, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.returncode, done.stdout


def by_hand():
    """What somebody set at the launcher: "on", "off" or None. From its file, so it holds while the launcher restarts.

    No file: nobody switched. A file that nobody can make sense of may be an "off", so it is one.
    """
    try:
        value = json.loads(SWITCH.read_text())
        hand, frozen = value["by_hand"], value.get("frozen", False)
    except FileNotFoundError:
        return None
    except (OSError, ValueError, LookupError, TypeError, AttributeError):
        return "off"
    if frozen is not False or hand is False:
        return "off"
    if hand is None:
        return None
    return "on" if hand is True else "off"


def merge(old, hand):
    """Two switches become one: off if either is off, on only if both are on, else automatic."""
    if "off" in (old, hand):
        return "off"
    return "on" if old == hand == "on" else None


def switch():
    """The machine's switch, with a choice from the gate's own time that is not carried over yet."""
    old = load_choice()
    return by_hand() if old is None else merge(old["choice"], by_hand())


def set_switch(choice):
    """Ask the launcher. None, or why it did not work. The gate's old choice is kept beside, for the way back."""
    words = ["accept", {"on": "on", "off": "off", None: "auto"}[choice]]
    if choice == "off":
        words += ["--why", "somebody switched it off at the Nix gate"]
    done = launcher(*words)
    if done is None or done[0] != 0:
        return "the launcher keeps the switch, and it does not answer: nothing is changed"
    # Its yes is not enough: it also says yes when it could not write the switch down.
    now = by_hand()
    if now != choice:
        return f"the launcher took it, but its switch still says {now or 'automatic'}, not {choice or 'automatic'}"
    old = STATE_DIR / "choice.json"
    if old.exists():
        old.replace(STATE_DIR / "choice.json.before")
    return None


def carry_over():
    old = load_choice()
    if old is None:
        return
    choice = merge(old["choice"], by_hand())
    if set_switch(choice) is None:
        log(f"the gate's own choice '{old['choice']}' is gone; the machine's switch is now {choice or 'automatic'}")


def write_atomic(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(dir=path.parent, prefix=".tmp-")
    with os.fdopen(handle, "w") as stream:
        json.dump(value, stream)
    os.chmod(temporary, 0o644)
    os.replace(temporary, path)


# On a machine that roams the agents' builds have a daemon of their own (_roaming), and a group each.
AGENTS = Path(os.environ.get("NIX_BUILDER_GATE_AGENTS", "/sys/fs/cgroup/system.slice/nix-agents.service"))


def agents_builds():
    """The agents' builds that run on a machine that roams."""
    found = []
    for build in AGENTS.glob("nix-build-*"):
        try:
            if "populated 1" in (build / "cgroup.events").read_text():
                found.append(build)
        except OSError:
            pass
    return found


def sessions():
    """PIDs of the remote build sessions that are still running."""
    folder = RUN_DIR / "sessions"
    alive = []
    for entry in folder.glob("*") if folder.is_dir() else []:
        pid = entry.name
        try:
            command = (PROC / pid / "cmdline").read_bytes().split(b"\0")
        except OSError:
            entry.unlink(missing_ok=True)
            continue
        # The session is the relay's process, with the daemon's command behind it.
        if any(part.endswith(b"nix") for part in command) and b"daemon" in command:
            alive.append(int(pid))
        else:
            entry.unlink(missing_ok=True)
    return alive


def decide(cfg, mac, mains, choice):
    """Return (accepting, reason, location). Pure: no I/O."""
    if cfg["mode"] != "home":
        # "off" by hand counts on every machine.
        return (False, "choice-off", "unknown") if choice == "off" else (True, "always", "unknown")
    if mac is None:
        location = "unknown"
    elif mac in cfg["homeMacs"]:
        location = "home"
    else:
        location = "away"
    if choice is not None:
        return choice == "on", "choice-" + choice, location
    if mac is None:
        return False, "no-network", location
    if location == "away":
        return False, "away", location
    if not mains:
        return False, "battery", location
    return True, "home", location


# The common rule's reasons in the words that the bar knows; any other is "condition", with its own words.
REASONS = {
    "fine": "home",
    "by-hand": "choice-on",
    "switched-off": "choice-off",
    "on-battery": "battery",
    "loses-charge": "battery",
    "away": "away",
}


def ask_condition(choice):
    """Return (accepting, reason, words) by the common rule. No answer, or one nobody understands, is a no."""
    words = ["condition", "start", "--json"] + (["--by-hand", choice] if choice else [])
    done = launcher(*words)
    try:
        said = json.loads(done[1])
        yes = done[0] == 0 and said["yes"] is True and said["version"] == 1
        return yes, REASONS.get(said["reason"], "condition"), str(said["words"])
    except (TypeError, ValueError, KeyError):
        return False, "condition", "the common rule gives no answer"


def refresh(cfg):
    """Return the full state, and write it down for the bar."""
    mac = gateway_mac() if cfg["mode"] == "home" else None
    choice = switch()
    mains = on_mains()
    accepting, reason, location = decide(cfg, mac, mains, choice)
    words = None
    if cfg.get("rule") == "condition":
        accepting, reason, words = ask_condition(choice)
    state = {
        "accepting": accepting,
        "reason": reason,
        "location": location,
        "power": "ac" if mains else "battery",
        "choice": choice,
        "running": len(sessions()) + len(agents_builds()),
    }
    if words:
        state["words"] = words
    try:
        write_atomic(RUN_DIR / "state.json", state)
    except OSError:
        pass
    # What the gate's own rule says, whichever is obeyed: that is what is compared.
    own = dict(zip(("accepting", "reason"), decide(cfg, mac, mains, choice)), choice=choice)
    return state, own


def compare(state):
    """Tell `condition` what was decided, and go on at once.

    The one that starts it ends before it does, so the relay, which this
    process becomes, never has a child it did not start. It gets none of the
    session's files: Nix speaks its protocol on them, and the session ends only
    when nobody has them open.
    """
    command = [CONDITION, "condition", "compare", "nix-gate", "yes" if state["accepting"] else "no"]
    command += ["--why", state["reason"]]
    if state["choice"]:
        command += ["--by-hand", state["choice"]]
    try:
        first = os.fork()
        if first:
            os.waitpid(first, 0)
            return
    except OSError:
        return
    try:
        os.setsid()
        if os.fork() == 0:
            nothing = os.open(os.devnull, os.O_RDWR)
            for stream in range(3):
                os.dup2(nothing, stream)
            os.closerange(3, 1024)
            # It outlives the program that takes its place: one that hangs ends too.
            signal.alarm(20)
            os.execv(command[0], command)
    finally:
        # Also after an error: this copy of the gate must never go on.
        os._exit(0)


def main(argv):
    cfg = config()
    command = argv[1] if len(argv) > 1 else "status"
    if command == "serve":
        # Never a carry-over here: a session waits for nothing but the decision.
        state, own = refresh(cfg)
        if cfg.get("compare", True):
            compare(own)
        if not state["accepting"]:
            log(f"refusing remote builds: {state['reason']}")
            return 1
        folder = RUN_DIR / "sessions"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / str(os.getpid())).touch()
        os.execv(sys.executable, [sys.executable, str(RELAY), DAEMON, *SERVE])
    if command == "status":
        carry_over()
        state, _ = refresh(cfg)
        if "--json" in argv:
            print(json.dumps(state))
        else:
            word = "accepting" if state["accepting"] else "refusing"
            print(f"{word} remote builds ({state['reason']}); {state['running']} running")
        return 0
    if command == "set" and len(argv) == 3 and argv[2] in ("on", "off", "default"):
        failed = set_switch(None if argv[2] == "default" else argv[2])
        if failed:
            log(failed)
            return 1
        state, _ = refresh(cfg)
        print(json.dumps(state))
        return 0
    if command == "stop":
        if cfg.get("roams"):
            # The guard sees it and ends the agents' daemon with its builds.
            (RUN_DIR / "stop").touch()
        for pid in sessions():
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass
        refresh(cfg)
        return 0
    if command == "refresh":
        carry_over()
        refresh(cfg)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
