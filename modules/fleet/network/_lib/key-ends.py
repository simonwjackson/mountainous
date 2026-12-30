"""Says which nodes of the tailnet have a key that ends soon (tailnet-key-ends.nix). Once a day.

A node whose key has ended is off the tailnet until somebody signs it in again. Tagged nodes and those of `tailnet-key-end off` never end.
Told: a node whose key ends within DAYS and that was seen within SEEN days. Again at 7 days, at 1 day, and when it has ended. A new key begins anew.
It ends with 1, and so its unit fails and Beszel says so, when Tailscale does not answer or the message does not go out; then the next look tells it."""

import argparse
from datetime import datetime, timedelta, timezone
import json
import os
import subprocess
import sys

STAGES = (0, 1, 7)
# For Simon. From here nobody can tell his laptop from an app that runs on one.
DO = (
    "After that day it cannot be reached through Tailscale.",
    "A phone, tablet or computer: open Tailscale on it and sign in again.",
    "An app of yours: ask an agent in Forgerie to keep it signed in.",
    "You no longer use it: do nothing.",
)


def when(text):
    """Tailscale writes nanoseconds and Z; year 1 stands for never."""
    return datetime.fromisoformat(text.replace("Z", "+00:00")) if text and not text.startswith("0001") else None


def ending(status, now, days, seen):
    """[(name, end, stage)], the soonest first. The stage is the smallest limit it is under."""
    found = []
    for node in [status["Self"], *(status.get("Peer") or {}).values()]:
        end = when(node.get("KeyExpiry"))
        last = now if node.get("Online") or node is status["Self"] else when(node.get("LastSeen"))
        if not end or not last or now - last > timedelta(days=seen) or end - now > timedelta(days=days):
            continue
        stage = next((s for s in STAGES if end - now <= timedelta(days=s)), days)
        found.append((node["DNSName"].split(".")[0] or node["HostName"], end, stage))
    return sorted(found, key=lambda n: n[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tailscale", default="tailscale")
    parser.add_argument("--notify", required=True)
    parser.add_argument("--state", required=True)
    parser.add_argument("--days", type=int, default=14)
    parser.add_argument("--seen", type=int, default=30)
    args = parser.parse_args()
    try:
        said = subprocess.run([args.tailscale, "status", "--json"], capture_output=True, text=True, timeout=60, check=True).stdout
        status = json.loads(said)
        if status["BackendState"] != "Running" or not status.get("Peer"):
            sys.exit(f"cannot look: Tailscale is {status['BackendState']}, {len(status.get('Peer') or {})} other nodes")
    except (OSError, subprocess.SubprocessError, ValueError, KeyError) as error:
        sys.exit(f"cannot look: {type(error).__name__} {(getattr(error, 'stderr', '') or '').strip()[-300:]}")
    found = ending(status, datetime.now(timezone.utc), args.days, args.seen)
    try:
        with open(args.state) as f:
            told = json.load(f)
    except (FileNotFoundError, ValueError):
        told = {}
    news = [(n, end, stage) for n, end, stage in found if stage < told.get(f"{n} {end.isoformat()}", args.days + 1)]
    print(f"{1 + len(status['Peer'])} nodes, {len(found)} end within {args.days} days, {len(news)} to tell")
    if news:
        day = lambda end: end.astimezone().strftime("%b %-d")
        lines = [f"{n}: {'ended' if stage == 0 else 'ends'} {day(end)}" for n, end, stage in news]
        body = "\n".join([*lines, *DO])
        title = f"Tailscale sign-in ends: {', '.join(n for n, _, _ in news[:3])}" + (f" and {len(news) - 3} more" if len(news) > 3 else "")
        try:
            subprocess.run([args.notify, "send", "--name", "tailnet-key-ends", "--summary", title, "--body", body], check=True, timeout=60)
        except (OSError, subprocess.SubprocessError) as error:
            sys.exit(f"not told: {type(error).__name__}")
    with open(args.state + ".new", "w") as f:
        json.dump({f"{n} {end.isoformat()}": stage for n, end, stage in found}, f)
    os.replace(args.state + ".new", args.state)


if __name__ == "__main__":
    main()
