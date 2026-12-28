"""Tell Simon when the password vault is away, open to strangers, or old.

It runs on the machine that keeps the backups, away from home, and looks at the
vault as an app does: over the tailnet, by its name, with its certificate. One
run is one look; a timer repeats it. It tells:

  - down: no answer for --after minutes, and once more when it is back
  - open: a stranger could make an account
  - old: Vaultwarden has a newer release than the one that runs. Bitwarden's
    apps update by themselves and can stop working with an old server
  - blind: no answer about releases for a week, so "old" would go unseen

What stays wrong is told again every week. Sign-up and releases are looked at
every six hours. The question about sign-up creates nothing: a closed vault
refuses it, and an open one answers with a token that is thrown away.

Exits 1 when a notification could not be sent; the next run tries again.
"""

import argparse
from dataclasses import asdict, dataclass, field
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

HOUR = 3600
WEEK = 7 * 24 * HOUR
MAX_ANSWER = 1 << 20


@dataclass
class Trouble:
    since: int
    told: int = 0
    seq: str = ""
    about: str = ""


@dataclass
class State:
    troubles: dict[str, Trouble] = field(default_factory=dict)
    # When sign-up and releases were last asked for, and when that last worked.
    asked: int = 0
    answered: int = 0


def log(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def fetch(url: str, body: dict | None = None):
    """(status, JSON or None). Status 0: no answer."""
    headers = {"Accept": "application/json", "User-Agent": "mountainous-vault-watch"}
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(body).encode()
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(urllib.request.Request(url, data, headers), timeout=20) as response:
            return response.status, json.loads(response.read(MAX_ANSWER))
    except urllib.error.HTTPError as error:
        return error.code, None
    except (OSError, ValueError, http.client.HTTPException) as error:
        log(f"{url}: {type(error).__name__}")
        return 0, None


def numbers(version) -> tuple[int, ...] | None:
    if not isinstance(version, str) or not re.fullmatch(r"v?\d{1,6}(\.\d{1,6}){1,3}", version):
        return None
    return tuple(int(part) for part in version.removeprefix("v").split("."))


def look(url: str, releases: str, state: State, now: int) -> dict[str, str | None]:
    """What each kind of trouble says now: words, or None for no trouble. A kind
    that was not looked at is absent, and stays as it was."""
    status, running = fetch(f"{url}/api/version")
    ours = numbers(running)
    if status != 200 or ours is None:
        return {"down": f"HTTP {status}" if status else "no answer"}
    seen: dict[str, str | None] = {"down": None}
    if now - state.asked < 6 * HOUR:
        return seen
    state.asked = now
    status, _ = fetch(
        f"{url}/identity/accounts/register/send-verification-email",
        {"email": "vault-watch@example.invalid", "name": "vault-watch", "receiveMarketingEmails": False},
    )
    if status == 400:
        seen["open"] = None
    elif 200 <= status < 300:
        seen["open"] = "yes"
    else:
        log(f"the question about sign-up got HTTP {status}")
    status, release = fetch(releases)
    newest = release.get("tag_name") if isinstance(release, dict) else None
    if numbers(newest):
        state.answered = now
        seen["old"] = f"{newest} is out, {running} runs" if numbers(newest) > ours else None
    state.answered = state.answered or now
    seen["blind"] = "yes" if now - state.answered > WEEK else None
    return seen


def words(kind: str, about: str, minutes: int, url: str, host: str) -> tuple[str, str]:
    return {
        "down": (
            "The password vault is down",
            f"{url} has not answered for {minutes} minutes ({about}). The apps still show the logins "
            f"they have. On {host}: systemctl status vaultwarden tsnet-proxy-vault.",
        ),
        "open": (
            "The password vault is open to strangers",
            f"Anybody on the tailnet can make an account at {url}. Look at SIGNUPS_ALLOWED on {host}.",
        ),
        "old": (
            "The password vault needs an update",
            f"Vaultwarden {about}. An old server can stop the Bitwarden apps from working. "
            "Ask an agent to update it: docs/operations/vault.md in mountainous.",
        ),
        "blind": (
            "Nobody watches for vault updates",
            "The question for new Vaultwarden releases has failed for a week. See journalctl -u vault-watch.",
        ),
    }[kind]


class Notifier:
    def __init__(self, binary: str, prefix: str):
        self.binary, self.prefix = binary, prefix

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
        return self.run("send", "--name", "vault-watch", "--summary", self.prefix + summary, "--body", self.prefix + body)

    def clear(self, seq: str) -> None:
        if re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._-]{0,63}", seq):
            self.run("clear", seq)


def tell(state: State, seen: dict[str, str | None], now: int, after: int, args, notifier: Notifier) -> bool:
    """Bring the state up to what was seen, and tell what is news. False: a message did not go out."""
    fine = True
    for kind, about in seen.items():
        trouble = state.troubles.get(kind)
        if about is None:
            if trouble and trouble.told and kind == "down":
                if notifier.send("The password vault is back", f"{args.url} answers again.") is None:
                    fine = False
                    continue
            if trouble:
                notifier.clear(trouble.seq)
                del state.troubles[kind]
            continue
        trouble = state.troubles.setdefault(kind, Trouble(now))
        if kind == "down" and now - trouble.since < after:
            continue
        # The same words once a week; a still newer release is news at once.
        same = kind == "down" or trouble.about == about
        if trouble.told and same and now - trouble.told < WEEK:
            continue
        seq = notifier.send(*words(kind, about, (now - trouble.since) // 60, args.url, args.host))
        if seq is None:
            fine = False
            continue
        notifier.clear(trouble.seq)
        trouble.told, trouble.seq, trouble.about = now, seq, about
    return fine


def load(path: Path) -> State:
    try:
        raw = json.loads(path.read_text())
        return State({kind: Trouble(**t) for kind, t in raw["troubles"].items()}, raw["asked"], raw["answered"])
    except FileNotFoundError:
        return State()
    except (ValueError, TypeError, KeyError, AttributeError) as error:
        log(f"state unreadable, starting anew: {type(error).__name__}")
        return State()


def save(path: Path, state: State) -> None:
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(asdict(state), indent=1))
    os.replace(temporary, path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--url", required=True, help="the vault, as the apps know it")
    parser.add_argument("--host", required=True, help="the machine it runs on, for the messages")
    parser.add_argument("--releases", required=True, help="answers with the newest release of Vaultwarden")
    parser.add_argument("--state", required=True, type=Path)
    parser.add_argument("--after", type=float, default=15, help="minutes until an outage is told")
    parser.add_argument("--notify", required=True, help="the notify program")
    parser.add_argument("--prefix", default="", help='put before every message, such as "TEST: "')
    args = parser.parse_args()

    state, now = load(args.state), int(time.time())
    seen = look(args.url, args.releases, state, now)
    for kind, about in seen.items():
        log(f"{kind}: {about or 'no'}")
    fine = tell(state, seen, now, int(args.after * 60), args, Notifier(args.notify, args.prefix))
    if not fine:
        state.asked = 0  # Ask again at once, or the message waits six hours.
    save(args.state, state)
    return 0 if fine else 1


if __name__ == "__main__":
    sys.exit(main())
