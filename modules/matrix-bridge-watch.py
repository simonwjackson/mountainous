"""Tell Simon when a bridge has lost his account, and when it is back.

A bridge that runs is not a bridge that is connected, and its own word is not
enough either: mautrix-discord says "connected" as soon as it has tried, and
mautrix-teams keeps saying CONNECTED while it looks for its lost connection.
So an account counts as connected only when two witnesses agree:

  - the bridge: every login is CONNECTED in the provisioning API, or, for the
    legacy API, the network has just answered a heartbeat
  - the kernel: a connection of the bridge's user to another machine is there
    twice, --gap seconds apart, and brought data in between. Every network
    answers a keep-alive within a minute. The connections of a bridge that
    tries again and again are gone sooner: an idle one closes after 90 seconds.

One run is one look at every bridge; a timer repeats it. An outage is told once
it has lasted --after minutes, and once more when it is over. An account that
was already out at the first look ever is an outage that he knows.

Prints states only. Exits 1 when a notification could not be sent; the next run
tries again.
"""

import argparse
from dataclasses import asdict, dataclass
import http.client
import json
import os
from pathlib import Path
import pwd
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

HEARTBEAT_SECONDS = 180
MAX_ANSWER = 1 << 20

SIGNED_OUT = {"BAD_CREDENTIALS", "LOGGED_OUT"}
CONNECTED = {"CONNECTED", "BACKFILLING"}


@dataclass(frozen=True)
class Look:
    """What one look at a bridge found: up, down, out (signed out) or none (no account)."""

    kind: str
    why: str = ""


@dataclass(frozen=True)
class Record:
    """What is known of a bridge between two looks. status: up, down or none."""

    status: str
    since: int = 0
    told: bool = False
    seq: str = ""


def log(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


# The bridge's word.


def fetch(url: str, secret: str):
    request = urllib.request.Request(url, headers={"Authorization": "Bearer " + secret})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(request, timeout=15) as response:
            answer = json.loads(response.read(MAX_ANSWER))
    except (OSError, ValueError, http.client.HTTPException) as error:
        return None, type(error).__name__
    return (answer, "") if isinstance(answer, dict) else (None, "odd answer")


def code(value) -> str:
    """A state or an error code. Anything else could hold an address or a name."""
    return value if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,60}", value) else ""


def read_v3(answer: dict) -> Look:
    logins = answer.get("logins")
    if not logins:
        return Look("none", "no account")
    for login in logins:
        state = login.get("state") if isinstance(login, dict) else None
        state = state if isinstance(state, dict) else {}
        event = code(state.get("state_event"))
        if event not in CONNECTED:
            why = " ".join(filter(None, [event or "no state", code(state.get("error"))]))
            return Look("out" if event in SIGNED_OUT else "down", why)
    return Look("up")


def read_legacy(answer: dict, now: float) -> Look:
    """The API's `connected` says only that the bridge has tried. A heartbeat is
    sent only after the network accepted the sign-in; before the first one its
    time is negative, while the time of the answer starts at the try."""
    discord = answer.get("Discord")
    discord = discord if isinstance(discord, dict) else {}
    if discord.get("logged_in") is not True:
        return Look("none", "no account")
    conn = discord.get("conn")
    conn = conn if isinstance(conn, dict) else {}
    for name, key in (("sent", "last_heartbeat_sent"), ("answered", "last_heartbeat_ack")):
        at = conn.get(key)
        if not isinstance(at, (int, float)) or at <= 0:
            return Look("down", f"no heartbeat {name}")
        if now - at / 1000 > HEARTBEAT_SECONDS:
            return Look("down", f"no heartbeat {name} for {int(now - at / 1000)} s")
    return Look("up")


# The kernel's word.


def loopback(address: str) -> bool:
    host = address.rsplit(":", 1)[0].strip("[]").split("%")[0].removeprefix("::ffff:")
    return host == "::1" or host.startswith("127.")


def received(listing: str) -> dict[tuple[int, int], int]:
    """(uid, inode) -> bytes from another machine, for each connection in `ss -tineH`."""
    found: dict[tuple[int, int], int] = {}
    owner = None
    for line in listing.splitlines():
        if line[:1].strip():
            fields = line.split()
            uid, inode = re.search(r"\buid:(\d+)", line), re.search(r"\bino:(\d+)", line)
            # A socket of root has no uid field, and no bridge runs as root.
            outside = uid and inode and len(fields) > 3 and not loopback(fields[3])
            owner = (int(uid[1]), int(inode[1])) if outside else None
        elif owner:
            count = re.search(r"\bbytes_received:(\d+)", line)
            found[owner] = int(count[1]) if count else 0
    return found


def live(ss: str, gap: float) -> set[int]:
    """The users with a connection that brought data during the gap."""

    def connections():
        command = [ss, "-tineH", "state", "established"]
        return received(subprocess.run(command, capture_output=True, text=True, timeout=30, check=True).stdout)

    before = connections()
    time.sleep(gap)
    return {owner[0] for owner, count in connections().items() if count > before.get(owner, count)}


def heard(bridge: dict, users: set[int]) -> Look:
    try:
        there = pwd.getpwnam(bridge["user"]).pw_uid in users
    except KeyError:
        there = False
    return Look("up") if there else Look("down", "nothing comes in from the network")


def look(bridge: dict, user: str, secret: str, users: set[int], now: float) -> Look:
    legacy = bridge["api"] == "legacy"
    path = "v1/ping" if legacy else "v3/whoami"
    query = urllib.parse.urlencode({"user_id": user})
    answer, problem = fetch(f"{bridge['url']}/_matrix/provision/{path}?{query}", secret)
    if answer is None:
        return Look("down", f"the bridge does not answer: {problem}")
    word = read_legacy(answer, now) if legacy else read_v3(answer)
    return heard(bridge, users) if word.kind == "up" else word


# From looks to outages.


def step(before: Record | None, seen: Look, now: int, after: int) -> tuple[Record, str]:
    """The new record, and what to tell: "", "lost" or "back"."""
    if seen.kind == "up":
        return Record("up"), "back" if before and before.status == "down" and before.told else ""
    if before is None:
        # Out before anyone looked: he knows. No account: nothing to lose.
        return (Record("none"), "") if seen.kind == "none" else (Record("down", now, told=True), "")
    if before.status == "none" and seen.kind == "none":
        return before, ""
    down = before if before.status == "down" else Record("down", now)
    lost = not down.told and now - down.since >= after
    return down, "lost" if lost else ""


def words(bridge: dict, news: str, seen: Look, minutes: int, host: str) -> tuple[str, str]:
    title = bridge["title"]
    if news == "back":
        return f"{title} is connected again", "Messages come and go again."
    if seen.kind in ("out", "none"):
        return f"{title} is signed out", f"No {title} message has come or gone for {minutes} minutes. Sign in again."
    return (
        f"{title} is not connected",
        f"No {title} message has come or gone for {minutes} minutes ({seen.why}). "
        f"On {host}: journalctl -u {bridge['unit']}.",
    )


class Notifier:
    def __init__(self, binary: str, name: str):
        self.binary, self.name = binary, name

    def run(self, *arguments: str) -> str | None:
        try:
            result = subprocess.run([self.binary, *arguments], capture_output=True, text=True, timeout=60)
        except (OSError, subprocess.TimeoutExpired) as error:
            log(f"notify {arguments[0]}: {type(error).__name__}")
            return None
        if result.returncode != 0:
            log(f"notify {arguments[0]}: exit {result.returncode}")
            return None
        return result.stdout.strip()

    def send(self, summary: str, body: str) -> str | None:
        return self.run("send", "--name", self.name, "--summary", summary, "--body", body)

    def clear(self, seq: str) -> None:
        # The "lost" item only; the news that it is over has already arrived.
        if re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._-]{0,63}", seq):
            self.run("clear", seq)


def load(path: Path) -> dict[str, Record]:
    try:
        return {name: Record(**record) for name, record in json.loads(path.read_text()).items()}
    except FileNotFoundError:
        return {}
    except (ValueError, TypeError, AttributeError) as error:
        log(f"state unreadable, starting anew: {type(error).__name__}")
        return {}


def save(path: Path, records: dict[str, Record]) -> None:
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps({name: asdict(record) for name, record in records.items()}, indent=1))
    os.replace(temporary, path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--config", required=True, type=Path, help="JSON: user, host, bridges")
    parser.add_argument("--secrets", required=True, type=Path, help="one file per bridge: its provisioning secret")
    parser.add_argument("--state", required=True, type=Path)
    parser.add_argument("--after", type=float, default=30, help="minutes until an outage is told")
    parser.add_argument("--gap", type=float, default=100, help="seconds between the two looks at the connections")
    parser.add_argument("--notify", required=True, help="the notify program")
    parser.add_argument("--ss", required=True, help="the ss program")
    args = parser.parse_args()

    config = json.loads(args.config.read_text())
    records = load(args.state)
    notifier = Notifier(args.notify, f"matrix-bridges-{config['host']}")
    users = live(args.ss, args.gap)
    failed = False
    for bridge in config["bridges"]:
        name, now = bridge["name"], time.time()
        secret = (args.secrets / name).read_text().strip()
        seen = look(bridge, config["user"], secret, users, now)
        before = records.get(name)
        record, news = step(before, seen, int(now), int(args.after * 60))
        log(f"{name}: {seen.kind}{f' ({seen.why})' if seen.why else ''}{f', telling: {news}' if news else ''}")
        if news:
            seq = notifier.send(*words(bridge, news, seen, int(now - record.since) // 60, config["host"]))
            if seq is None:
                # Not told: remember only since when, and try again next time.
                failed, record = True, before if news == "back" else record
            elif news == "lost":
                record = Record("down", record.since, told=True, seq=seq)
            else:
                notifier.clear(before.seq)
        records[name] = record
        save(args.state, records)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
