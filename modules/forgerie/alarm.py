"""Is Forgerie on fuji there? Asked from another machine, since the agents live in it and cannot help when it is off.

One run is one look; a timer repeats it every minute. What a look finds:

  up       the hub answered. An open port proves nothing: the server opens it before its database, and what is asked meanwhile
           waits. So this sends one line, and only an answer counts. It has no token; the hub itself answers "Wrong token".
  off      fuji is there, and nothing listens on the port
  silent   the port is open and no answer comes: it starts, or it hangs
  gone     fuji cannot be reached, but the place where notifications go can
  blind    neither can be reached: this machine's own line is down, so this says nothing about fuji

One message when it is off or gone for --after minutes, or not up for --slow minutes whatever it is; one when it is back, which takes
two good looks in a row. Only time that was watched counts: not while this machine was off or blind.

Exits 1, so that the unit fails and Beszel reports it, when it was blind for --after minutes or when a message could not be sent. The
next look tries again. An outage of Forgerie is no failure of this unit.
"""

import argparse
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

FRESH = {"since": 0, "last": 0, "bad": 0, "blind": 0, "good": 0, "told": False}
AFTER, SLOW = 5, 12  # minutes; forgerie-alarm.nix says why
STEP = 90  # seconds: two looks further apart than this left a gap that nobody watched


def reach(address: tuple[str, int], timeout: float) -> str:
    try:
        socket.create_connection(address, timeout).close()
        return "open"
    except ConnectionRefusedError:
        return "refused"
    except OSError:
        return "no way"


def ask(address: tuple[str, int], timeout: float, patience: float) -> str:
    """up, off, silent or no way."""
    try:
        line = socket.create_connection(address, timeout)
    except ConnectionRefusedError:
        return "off"
    except OSError:
        return "no way"
    end = time.monotonic() + patience
    answer = b""
    with line:
        try:
            line.sendall(b'{"type":"ping"}\n')
            while b"\n" not in answer and len(answer) < 1 << 16 and (left := end - time.monotonic()) > 0:
                line.settimeout(left)
                more = line.recv(4096)
                if not more:
                    break
                answer += more
            said = json.loads(answer.split(b"\n")[0])
        except (OSError, ValueError):
            return "silent"
    return "up" if isinstance(said, dict) and "type" in said else "silent"


def look(args) -> str:
    for turn in range(3):  # a restart of the server leaves the port closed for some seconds
        if turn:
            time.sleep(args.pause)
        found = ask(args.server, args.connect, args.patience)
        if found in ("up", "silent"):
            return found
    if found == "off":
        return found
    # The port gives no sign at all. fuji's own ssh says whether the machine is there.
    if reach(args.machine, args.connect) != "no way":
        return "off"
    return "gone" if reach(args.witness, args.connect) != "no way" else "blind"


def step(state: dict, found: str, now: int, after: int, slow: int) -> tuple[dict, str]:
    """The new state, and what to tell: "", "lost" or "back"."""
    s = {**FRESH, **state}
    watched = min(max(now - s["last"], 0), STEP) if s["last"] else 0
    s["last"] = now
    if found == "blind":
        # What was counted stays; the time from here to the next look that sees something was not watched.
        return {**s, "last": 0, "good": 0, "blind": s["blind"] + max(watched, 60)}, ""
    s["blind"] = 0
    if found == "up":
        s["good"] += 1
        if s["good"] < 2 and s["since"]:
            return s, ""
        return {**FRESH, "last": now, "good": s["good"]}, "back" if s["told"] else ""
    s["good"] = 0
    if s["since"]:
        s["bad"] += watched
    else:
        s.update(since=now, bad=0)
    lost = not s["told"] and s["bad"] >= (slow if found == "silent" else after)
    return s, "lost" if lost else ""


def words(news: str, found: str, minutes: int, here: str) -> tuple[str, str]:
    if news == "back":
        return "Forgerie is back", f"It answers again, after about {minutes} minutes."
    if found == "gone":
        return (
            "fuji cannot be reached",
            f"{here} has had no answer from the machine for {minutes} minutes, so Forgerie is away too. "
            "Is it on? Oracle's console shows it.",
        )
    what = "It is on, but gives no answer" if found == "silent" else "It is off; fuji itself is there"
    return (
        "Forgerie does not answer",
        f"{what}, for {minutes} minutes. No agent can help: they live in it. "
        "How the last update ended: ssh root@fuji journalctl -u forgerie-update -n 12",
    )


def send(notify: str, name: str, summary: str, body: str) -> bool:
    command = [notify, "send", "--name", name, "--summary", summary, "--body", body]
    try:
        return subprocess.run(command, stdout=subprocess.DEVNULL, timeout=30).returncode == 0
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"notify: {type(error).__name__}", file=sys.stderr)
        return False


def load(path: Path) -> dict:
    try:
        state = json.loads(path.read_text())
        return {k: state[k] for k in FRESH}
    except FileNotFoundError:
        return {}
    except (ValueError, TypeError, KeyError) as error:
        print(f"state unreadable, starting anew: {type(error).__name__}", file=sys.stderr)
        return {}


def save(path: Path, state: dict) -> None:
    new = path.with_suffix(".new")
    new.write_text(json.dumps(state))
    os.replace(new, path)


def place(text: str) -> tuple[str, int]:
    host, port = text.rsplit(":", 1)
    return host, int(port)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", required=True, type=place, help="Forgerie, HOST:PORT")
    parser.add_argument("--machine", required=True, type=place, help="its machine's ssh")
    parser.add_argument("--witness", required=True, type=place, help="where notifications go")
    parser.add_argument("--state", required=True, type=Path)
    parser.add_argument("--notify", required=True, help="the notify program")
    parser.add_argument("--name", required=True, help="this machine")
    parser.add_argument("--after", type=int, default=AFTER, help="minutes off or gone until it is told")
    parser.add_argument("--slow", type=int, default=SLOW, help="minutes silent until it is told")
    parser.add_argument("--connect", type=float, default=6, help="seconds for a connection")
    parser.add_argument("--patience", type=float, default=20, help="seconds for an answer")
    parser.add_argument("--pause", type=float, default=4, help="seconds between two tries of one look")
    parser.add_argument("--now", type=int, help="for a test: the time")
    args = parser.parse_args()

    before = load(args.state)
    found = look(args)
    now = args.now or int(time.time())
    state, news = step(before, found, now, args.after * 60, args.slow * 60)
    print(found + (f", telling: {news}" if news else ""))
    failed = state["blind"] >= args.after * 60
    if failed:
        print("cannot ask: this machine reaches neither fuji nor the notifications", file=sys.stderr)
    if news:
        since = state["since"] if news == "lost" else before["since"]
        sent = send(args.notify, f"forgerie-{args.name}", *words(news, found, max(1, round((now - since) / 60)), args.name))
        if sent:
            state["told"] = news == "lost"
        else:
            failed = True
            if news == "back":  # still to be told
                state = {**before, "last": now}
    save(args.state, state)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
