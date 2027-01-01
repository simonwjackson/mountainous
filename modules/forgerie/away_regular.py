#!/usr/bin/env python3
"""The regular run that makes room on fuji: a probe that only looks, and a run that sends away what rests. It removes nothing itself:
every folder goes through `forgerie-away send`, with its rule and its two checked copies. What a copy does not keep stands in its help.

  forgerie-away-regular probe            one JSON line for each thing that is true now; exit 3: the same as at the last look
  forgerie-away-regular places           which places answer and have room; exit 5 with fewer than two
  forgerie-away-regular run [--minutes N]   sends what may go, the biggest first. AWAY_YES="automation ID": the one that started this chat

Exits of `run`: 0 all sent, 3 nothing to send, 4 not now (the nightly copy, little room, the time was over, or another run), 5 fewer than
two places, 6 a folder did not go, or one is CUT OFF and its line says how it comes right, 7 without his yes, 8 it was interrupted.
INT, TERM and HUP stop it: it passes that on to the send and waits for it. The settings: FORGERIE_AWAY_SETTINGS, a JSON file with places
(["ACCOUNT@HOST:/FOLDER", ...], the first two good ones on two machines count), never (["CHAT/FOLDER", ...]), and the marks of the probe."""
import fcntl, json, os, re, runpy, shlex, signal, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.environ.get("FORGERIE_AWAY_TOOL", HERE + "/away.py")
GB = 10**9
SETTINGS = {
    "places": [], "never": [], "workGb": 5, "freeGb": 30, "unallocatedGb": 6,
    "disk": "/permafrost", "stopBelowGb": 15, "leaveThereGb": 50, "lookHours": 5,
    "quietFrom": "02:30", "quietTo": "04:20",
}


def settings():
    path = os.environ.get("FORGERIE_AWAY_SETTINGS", "/etc/forgerie-away.json")
    with open(path) as f:
        return {**SETTINGS, **json.load(f)}


def out(*command, timeout=60):
    return subprocess.run(command, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)


def free(s):
    d = os.statvfs(s["disk"])
    return d.f_bavail * d.f_frsize


def tool():
    return runpy.run_path(TOOL, run_name="forgerie_away")


def may_go(s):
    """[(folder, bytes)] under the rule of forgerie-away, the biggest first."""
    rows = tool()["rule"]()
    return sorted(((r[0], r[3] * 1e6) for r in rows if r[2] == "goes" and r[0] not in s["never"]), key=lambda r: -r[1])


def look(s, state):
    """What is true now: {key: title}."""
    true = {}
    room = free(s) / GB
    if room < s["freeGb"]:
        true["free"] = f"fuji has {room:.0f} GB free, less than {s['freeGb']}"
    usage = re.search(r"Device unallocated:\s+(\d+)", out("btrfs", "filesystem", "usage", "-b", s["disk"]).stdout)
    if not usage:
        sys.exit("btrfs does not say how much is unallocated")
    left = int(usage[1]) / GB
    if left < s["unallocatedGb"]:
        true["unallocated"] = f"fuji has {left:.1f} GB unallocated, less than {s['unallocatedGb']}"
    # The rule reads every folder, a minute of disk. So not at each look.
    count = state.get("count", {})
    if time.time() - count.get("at", 0) > s["lookHours"] * 3600:
        folders = may_go(s)
        count = state["count"] = {"at": time.time(), "folders": len(folders), "bytes": sum(b for _, b in folders)}
    if count["bytes"] >= s["workGb"] * GB:
        true["work"] = f"{count['folders']} finished folders may leave fuji, {count['bytes'] / GB:.1f} GB"
    return true


def probe(s):
    folder = os.environ.get("FORGERIE_PROBE_STATE") or os.path.expanduser("~/.local/state/forgerie-away-regular")
    os.makedirs(folder, exist_ok=True)
    path = folder + "/looked.json"
    try:
        state = json.load(open(path))
    except (OSError, ValueError):
        state = {}
    # A run has moved folders since: count again.
    if os.environ.get("FORGERIE_PROBE_FRESH") == "1" or state.get("count", {}).get("at", 0) < ran():
        state.pop("count", None)
    true = look(s, state)
    same = state.get("keys") == sorted(true) and os.environ.get("FORGERIE_PROBE_FRESH") != "1"
    state["keys"] = sorted(true)
    with open(path + ".new", "w") as f:
        json.dump(state, f)
    os.replace(path + ".new", path)
    if same:
        return 3
    for key, title in true.items():
        print(json.dumps({"key": key, "title": title, "room": "Room on fuji"}))
    return 0


def marker():
    return os.path.expanduser("~/.local/state/forgerie-away-regular.ran")


def ran():
    try:
        return os.stat(marker()).st_mtime
    except OSError:
        return 0


def good_places(s, need):
    """The places that answer, have the folder, can be written, have python and room, each on a machine of its own and none on this one.
    Says what is wrong with the others."""
    good, seen = [], {open("/etc/machine-id").read().strip(): "this machine"}
    for place in s["places"]:
        who, folder = place.split(":", 1)
        q = shlex.quote(folder)
        script = (
            f"cd {q} && t=$(mktemp .place-XXXXXX) && rm -f \"$t\" && "
            "for p in /run/current-system/sw/bin/python3 /nix/store/*-python3-3.1[34]*/bin/python3; do \"$p\" -c 1 2>/dev/null && ok=1 && break; done; "
            '[ "${ok:-}" = 1 ] && cat /etc/machine-id && df -B1 --output=avail . | tail -n 1'
        )
        try:
            said = out("ssh", "-F", "/dev/null", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", who, script, timeout=40)
            words = said.stdout.split()
            machine, room = (words[0], int(words[1])) if said.returncode == 0 and len(words) == 2 and re.fullmatch("[0-9a-f]{32}", words[0]) else (None, None)
            why = (said.stderr.strip().splitlines() or ["no answer"])[-1][:160]
        except subprocess.TimeoutExpired:
            room, why = None, "no answer in 40 s"
        if room is None:
            print(f"{place}: not good: {why}")
        elif machine in seen:
            print(f"{place}: not a place of its own: it is {seen[machine]}")
        elif room < need + s["leaveThereGb"] * GB:
            print(f"{place}: too little room: {room / GB:.0f} GB free")
        else:
            print(f"{place}: good, {room / GB:.0f} GB free")
            good.append((who, folder))
            seen[machine] = place
    return good


def minutes_for(bytes_):
    """The most that one folder may take. On 2027-01-01 1.4 GB took 6 minutes to both places, on a busy disk."""
    return 10 + 6 * bytes_ / GB


def quiet(s, minutes):
    """Whether the nightly copy runs now, or begins before so many minutes are over."""
    now = time.time()
    return any(s["quietFrom"] <= time.strftime("%H:%M", time.localtime(now + m * 60)) < s["quietTo"] for m in range(0, int(minutes) + 1, 5))


class Stop:
    """Whether somebody interrupted this run, and the send that has to hear of it. Nothing is broken off: each step looks here."""

    by = None
    child = None


def listen():
    def stop(number, _):
        if Stop.by:
            return  # the send heard it already, and is waited for
        Stop.by = signal.Signals(number).name
        if Stop.child:
            Stop.child.send_signal(signal.SIGINT)

    for one in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(one, stop)


def send(name, env, seconds):
    """One `forgerie-away send`, in a session of its own, so that only this run interrupts it. When the time is over, or the run is
    stopped, it gets an INT: it puts the folder back, or ends what it is taking away. This waits for it either way."""
    Stop.child = child = subprocess.Popen(
        ["nice", "-n", "15", "ionice", "-c3", sys.executable, TOOL, "send", name],
        env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
    )
    if Stop.by:  # it came while the send was being started
        child.send_signal(signal.SIGINT)
    try:
        said, wrong = child.communicate(timeout=seconds)
    except subprocess.TimeoutExpired:
        child.send_signal(signal.SIGINT)
        said, wrong = child.communicate()
    Stop.child = None
    last = (said.strip().splitlines() or [""])[-1]
    print(last if last.startswith("AWAY ") else f"DID NOT GO {name} ({child.returncode}): {(wrong or said).strip()[-300:]}", flush=True)
    return child.returncode == 0 and last.startswith("AWAY ")


def run(s, minutes):
    """Whatever ends it, a folder that is cut off is said, and then it never ends as if all were well."""
    os.makedirs(os.path.dirname(marker()), exist_ok=True)
    lock = open(marker() + ".lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("another run is at it")
        return 4
    try:
        tool()["yes"]()
    except SystemExit as error:
        print(error)
        return 7
    listen()
    code = 6 if cut_off() else send_all(s, minutes)
    if Stop.by:
        print(f"interrupted by {Stop.by}")
        code = 8
    with open(marker(), "w") as f:
        f.write("")
    return 6 if cut_off(say=True) else code


def cut_off(say=False):
    found = tool()["cut_off"]()
    for name, command in found if say else ():
        print(f"CUT OFF: {name}. `{command}` puts it right")
    return bool(found)


def send_all(s, minutes):
    begun = time.time()
    folders = may_go(s)
    if not folders:
        print("nothing may go")
        return 3
    sent = size = code = 0
    for name, bytes_ in folders:
        if Stop.by:
            break
        # Looked at anew before each one: a place can go away in the middle of a run.
        if quiet(s, minutes_for(bytes_)) or free(s) < s["stopBelowGb"] * GB or time.time() - begun > minutes * 60:
            print("stops here: the nightly copy is near, little room, or the time is over")
            code = 4
            break
        places = good_places(s, bytes_)
        if len(places) < 2:
            print(f"REFUSED: {len(places)} of 2 places are good. Nothing more leaves fuji")
            code = 5
            break
        if Stop.by:
            break
        (one, there), (two, second) = places[:2]
        if not send(name, {**os.environ, "AWAY_HOST": one, "AWAY_THERE": there, "AWAY_SECOND": f"{two}:{second}"}, minutes_for(bytes_) * 60):
            code = 6
            break
        sent, size = sent + 1, size + bytes_
    print(f"sent {sent} of {len(folders)}, {size / GB:.1f} GB; {free(s) / GB:.1f} GB free")
    return code


def main():
    a = sys.argv[1:]
    if a == ["probe"]:
        return probe(settings())
    if a == ["places"]:
        return 0 if len(good_places(settings(), 0)) >= 2 else 5
    if a[:1] == ["run"] and (len(a) == 1 or len(a) == 3 and a[1] == "--minutes" and a[2].isdigit()):
        return run(settings(), int(a[2]) if len(a) == 3 else 90)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main())
