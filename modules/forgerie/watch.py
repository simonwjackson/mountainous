"""Watches one update of Forgerie on fuji from another machine: a plain loop, no model. A model is called only when something has to be done.

  forgerie-watch begin <TASK.md   first sees that it can: fuji answers, Forgerie answers, `pi` is there. Then it watches in a unit of
                                  its own, which does not end with this shell. TASK.md is what `pi` gets if it is needed; it is kept
                                  here, since fuji cannot be read then.
  forgerie-watch status           whether it watches, and its last lines

Begin it before `forgerie-update go`. Every 20 s it reads the lines of the unit forgerie-update and asks Forgerie itself. How it asks, and
for how long an answer may stay out, is alarm.py's, the same as in the alarm on aka: 5 min off, 12 min silent.

While the unit still runs, `pi` waits --hold minutes, and then may only look, once. The watch goes on after each call: `pi` is called again
at ALARM, or when the unit has ended and nothing answers for the limit. One call at a time, --calls in all.

It ends by itself: 0 when the update came to its end (GOOD, BACK, STOP, stopped) and Forgerie answers; 1 the same, but `pi` was called; 2 when
the update did not begin, or ended without a word; 3 when its time was over.
"""

import argparse
import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import sys
import time

import alarm

HOME = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "forgerie-watch"
UNIT = "forgerie-watch"
SSH = "ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=8 root@fuji"
END = re.compile(r"(?<!NOT )GOOD:|BACK:|STOP:|stopped; nothing was changed|ALARM")
BEGIN = re.compile(r" (from /\S+ to /\S+$|an update was cut, )")
MINE = re.compile(r"^\d+:\d\d:\d\d [AP]M ")


def say(*words) -> None:
    print(time.strftime("%-I:%M:%S %p"), *words, flush=True)


def unit(args, since: int) -> tuple[str, list[str]]:
    """The state of the update's unit and its own lines; ("", []) when fuji does not say."""
    ask = f"systemctl is-active forgerie-update; journalctl -q -u forgerie-update -o cat --no-pager -n 500 --since=@{since}"
    try:
        said = subprocess.run([*shlex.split(args.ssh), ask], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return "", []
    first, *lines = said.splitlines() or [""]
    return first, [line for line in lines if MINE.match(line)]


def verdict(lines: list[str]) -> str:
    """The line that says how the last try ended, if one does. It is not always the last line."""
    found = ""
    for line in lines:
        found = "" if BEGIN.search(line) else line if END.search(line) else found
    return found


def call(args, why: str, lines: list[str], look_only: bool) -> None:
    say(f"calls pi{', only to look' if look_only else ''}: {why}")
    facts = "\n".join(lines[-15:]) or "none"
    if look_only:
        order = (
            "The unit STILL RUNS: only look and write what you see, change nothing. It may be putting the version before back. The program "
            "goes on watching and calls again when a repair is needed. The task of the watch follows, only so that you know what this is about."
        )
    else:
        order = (
            "You are called because something has to be done NOW. Do not wait for the update and do not watch it: the program does. The task "
            "of the watch follows. Go to its part about the repair, and stay until that is done or its rules say stop."
        )
    task = f"A program watches an update. What it found: {why}.\nThe last lines of the update:\n{facts}\n\n{order}\n\n{(HOME / 'task.md').read_text()}"
    try:
        # A group of its own: when its time is over, what it started ends too, so that never two are at work.
        pi = subprocess.Popen(
            [*shlex.split(args.pi), "-p", "--no-session", "--no-mcp", task],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)  # fmt: skip
    except OSError as error:
        say(f"PI DID NOT DO IT: {error}")
        return
    try:
        said, _ = pi.communicate(timeout=args.look_time if look_only else 45 * 60)
        say(f"pi ended with {pi.returncode}:\n{said.strip()[-4000:]}")
    except subprocess.TimeoutExpired:
        os.killpg(pi.pid, signal.SIGKILL)
        pi.wait()
        say("PI DID NOT END in its time, and was stopped")


def watch(args) -> int:
    start = int(time.time())
    state: dict = {}
    seen = begun = 0
    before = ""
    quiet = None  # since when nothing runs although no line says how it ended
    told = time.monotonic()
    held = looked = False
    ended = None
    calls = 0
    answered = ""  # the ALARM that `pi` was called for already
    while time.time() - start < args.hours * 3600:
        turn = time.monotonic()
        found = alarm.look(args)
        now = int(time.time())
        state, news = alarm.step(state, found, now, args.after * 60, args.slow * 60)
        active, lines = unit(args, args.since or start)
        for line in lines[seen:]:
            say("fuji:", line)
        seen = max(seen, len(lines))
        if found != before or time.monotonic() - told > 300:
            say(f"Forgerie: {found}; the update: {active or 'fuji does not say'}")
            before, told = found, time.monotonic()
        begun = begun or bool(lines) or active == "active"
        runs = active in ("active", "activating", "deactivating")
        ended = None if runs or not active else ended or now  # since when fuji says that nothing runs
        settled = ended and now - ended >= args.settle  # after a kill or a restart of fuji, forgerie-update-finish begins a little later
        end = verdict(lines)
        why = ""
        if "ALARM" in end and end != answered and not runs:
            why = "the update says ALARM"
        elif news == "lost" and not settled and (looked or (ended or now - state["since"] < args.hold * 60)):
            if not held:
                say(f"Forgerie does not answer ({found}), but the update still runs, or fuji does not say: pi waits")
            held = True
        elif news == "lost":
            why = f"Forgerie does not answer for {max(1, (now - state['since']) // 60)} minutes ({found})"
        if why and calls < args.calls:
            calls += 1
            call(args, why, lines, look_only=not settled and not (end and not runs))
            told = 0  # says at the next look how it is
            if not settled and not (end and not runs):
                looked = True  # what was counted stays: when the unit ends and nothing answers, the next call comes at once
            else:
                answered, state = end, {}  # the limit begins anew
            if calls == args.calls:
                say("that was the last call; I only watch now")
            continue
        if active and not runs and found == "up":
            if (end and not calls) or (calls and state["good"] > 1):
                say(f"{'the update came to its end' if end else 'nothing runs any more'}, and Forgerie answers")
                return 1 if calls else 0
            quiet = quiet or now
            if now - quiet > (args.wait if not begun else 10) * 60:
                say("the update did not begin" if not begun else "the update ended without a word; Forgerie answers")
                return 2
        else:
            quiet = None
        time.sleep(max(0, args.every - (time.monotonic() - turn)))
    say("my time is over")
    return 3


def begin(args, words: list[str]) -> int:
    task = sys.stdin.read()
    if not task.strip():
        sys.exit("no task: forgerie-watch begin <TASK.md")
    wrong = []
    if not unit(args, 0)[0]:
        wrong.append("fuji does not let me read the unit")
    if (found := alarm.look(args)) != "up":
        wrong.append(f"Forgerie: {found}")
    try:
        subprocess.run([*shlex.split(args.pi), "--version"], stdin=subprocess.DEVNULL, capture_output=True, timeout=60, check=True)
    except (OSError, subprocess.SubprocessError):
        wrong.append("pi does not run")
    if wrong:
        sys.exit("NO WATCH: " + "; ".join(wrong))
    HOME.mkdir(parents=True, exist_ok=True)
    (HOME / "task.md").write_text(task)
    subprocess.run(["systemctl", "--user", "reset-failed", UNIT], stderr=subprocess.DEVNULL)
    subprocess.run(
        ["systemd-run", "--user", "--quiet", f"--unit={UNIT}", "-E", f"PATH={os.environ['PATH']}", "-E", "TZ=America/Denver", "-E", "TZDIR=/etc/zoneinfo",
         "-E", f"XDG_STATE_HOME={HOME.parent}", sys.executable, "-B", os.path.realpath(__file__), "watch", *words], check=True)  # fmt: skip
    print("It watches. `forgerie-watch status` says what it saw.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("what", choices=["begin", "watch", "status"])
    parser.add_argument("--server", type=alarm.place, default="100.69.49.119:4410", help="Forgerie, HOST:PORT")
    parser.add_argument("--machine", type=alarm.place, default="100.69.49.119:22", help="its machine's ssh")
    parser.add_argument("--witness", type=alarm.place, default="ntfy.hummingbird-lake.ts.net:443")
    parser.add_argument("--ssh", default=SSH, help="what runs a command on fuji as root")
    parser.add_argument("--pi", default="pi")
    parser.add_argument("--after", type=float, default=alarm.AFTER, help="minutes off or gone")
    parser.add_argument("--slow", type=float, default=alarm.SLOW, help="minutes silent")
    parser.add_argument("--wait", type=float, default=30, help="minutes for the update to begin")
    parser.add_argument("--hold", type=float, default=25, help="minutes that pi waits while the update still runs")
    parser.add_argument("--settle", type=float, default=120, help="seconds that nothing has to run before a repair")
    parser.add_argument("--calls", type=int, default=3, help="calls of pi in all")
    parser.add_argument("--look-time", type=float, default=600, help="seconds for the call that may only look")
    parser.add_argument("--hours", type=float, default=2.5)
    parser.add_argument("--every", type=float, default=20, help="seconds")
    parser.add_argument("--since", type=int, default=0, help="lines of the unit from this time on; 0: from the start of the watch")
    parser.add_argument("--quick", action="store_true", help="for a test: short waits within one look")
    args = parser.parse_args()
    args.connect, args.patience, args.pause = (0.3, 0.3, 0) if args.quick else (6, 20, 4)
    if args.what == "watch":
        return watch(args)
    if args.what == "begin":
        return begin(args, sys.argv[2:])
    subprocess.run(["systemctl", "--user", "is-active", UNIT])
    return subprocess.run(["journalctl", "--user", "-u", UNIT, "-o", "cat", "--no-pager", "-n", "20"]).returncode


if __name__ == "__main__":
    sys.exit(main())
