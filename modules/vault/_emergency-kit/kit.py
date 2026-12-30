"""Makes the kit in ~/kit from two answers. window.py asks them; README.md says the rest."""

import base64
import ctypes
import json
import os
import resource
import secrets
import shutil
import tempfile
import unicodedata
from datetime import datetime, timezone
from pathlib import Path

import content
import sealed
import sources
import vault
from sources import KitError

HERE = Path(__file__).resolve().parent
SOURCES = Path(os.environ.get("KIT_SOURCES", HERE / "sources"))
SERVER = os.environ.get("KIT_SERVER", "https://vault.hummingbird-lake.ts.net")
EMAIL = os.environ.get("KIT_EMAIL", "simon@simonwjackson.io")
PLACE = Path.home() / "kit"
WORDS_IN_PASSPHRASE = 7  # of 2048 words: 77 bits
SHORTEST_PASSPHRASE = 16
FAT_LIMIT = 4 * 1024**3 - 1
STEPS = ("Signing in to Bitwarden", "Fetching your passwords", "Fetching the copy of the server",
         "Locking the kit", "Checking that it opens")


def guard_memory():
    """No secret in a crash dump, for other programs, or on the swap disk."""
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    disk_swap = [line for line in Path("/proc/swaps").read_text().splitlines()[1:] if "zram" not in line]
    group = Path("/proc/self/cgroup").read_text().strip().rpartition("::")[2]
    limit = Path(f"/sys/fs/cgroup{group}/memory.swap.max")
    if disk_swap and not (limit.exists() and limit.read_text().strip() == "0"):
        raise KitError("Start this with ./run: this way your passwords could reach the disk.")
    PR_SET_DUMPABLE = 4
    ctypes.CDLL(None).prctl(PR_SET_DUMPABLE, 0, 0, 0, 0)
    os.umask(0o077)


def suggest_passphrase():
    words = (HERE / "words.txt").read_text().split()
    return " ".join(secrets.choice(words) for _ in range(WORDS_IN_PASSPHRASE))


def tidy_passphrase(typed):
    """The page does the same, so that a stray space does not lock anybody out."""
    return " ".join(unicodedata.normalize("NFC", typed).split())


class WrongPassphrase(Exception):
    """It does not open the kit that is here, so it is not the one on the paper."""


def has_kit():
    return (PLACE / sealed.PAGE).is_file() and (PLACE / sealed.KIT).is_file()


def _same_as_before(passphrase):
    """The passphrase that opens the older kit. Its page tries small letters too."""
    for typed in dict.fromkeys((passphrase, passphrase.lower())):
        if sealed.open_page(PLACE, typed) is not None:
            return typed
    raise WrongPassphrase


def make_kit(password, passphrase, code, report, keep=False):
    """`report(n)` says that step n of STEPS has begun. With `keep` the passphrase must open
    the older kit, so that the paper stays valid. Returns how many items the kit holds, and
    from when its copy of the server is.
    Raises WrongPassphrase, WrongPassword, NeedsCode or KitError; the older kit is then as it was."""
    if PLACE.exists() and any(PLACE.iterdir()) and not (PLACE / sealed.KIT).is_file():
        raise KitError("The folder “kit” holds something else. Tell the chat to move it, then try again.")
    cache = Path.home() / ".cache"
    cache.mkdir(exist_ok=True)
    for stale in cache.glob("emergency-kit-*"):  # an earlier run was cut off
        shutil.rmtree(stale, ignore_errors=True)
    with tempfile.TemporaryDirectory(prefix="emergency-kit-", dir=cache) as folder:
        work = Path(folder)
        report(0)
        if keep:
            passphrase = _same_as_before(passphrase)
        (work / "bw").mkdir()
        export, items = vault.fetch(SERVER, EMAIL, password, code, work / "bw", lambda: report(1))
        report(2)
        fetched = _fetch_sources(work)
        report(3)
        payload, small_files = _compose(export, items, password, fetched)
        _write(payload, small_files, passphrase, fetched["repo"], work, report)
    return len(items), fetched["newest"]


def _fetch_sources(work):
    fetched = {"key": sources.main_key(SOURCES), "guide": sources.guide(SOURCES),
               "stand-ins": sources.stand_ins(SOURCES),
               "password": sources.vault_password(SOURCES), "repo": work / "repo",
               "state": sources.state_backup(SOURCES)}
    sources.vault_repo(SOURCES, fetched["repo"])
    fetched["newest"] = sources.newest_copy(fetched["repo"], fetched["password"])
    return fetched


def _compose(export, items, password, fetched):
    """What the page holds, and the small files of kit.age."""
    guide, copy_password = fetched["guide"], fetched["password"] + "\n"
    payload = {
        "version": 2, "made": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        "vaultCopy": fetched["newest"].isoformat(), "items": items,
        "bitwarden": {"server": SERVER, "email": EMAIL, "password": password},
        "helperText": content.HELPER_TEXT,
        "files": {
            "vault-guide.md": {"label": "the restore guide", "text": guide},
            "vault-stand-ins.md": {"label": "how the server’s machines work", "text": fetched["stand-ins"]},
            "vault-copy-password.txt": {"label": "the password of the server’s copy", "text": copy_password},
            "zao-master-key.age": {"label": "Simon’s locked main key", "base64": base64.b64encode(fetched["key"]).decode()},
            **{name: {"label": "for the other backups", "text": data.decode()} for name, data in fetched["state"].items()},
        },
    }
    small_files = {
        "read-first.txt": content.READ_FIRST.encode(),
        "all-passwords.json": json.dumps(export, ensure_ascii=False, indent=1).encode(),
        "bitwarden-sign-in.txt": f"Website: {SERVER}\nEmail: {EMAIL}\nMaster password: {password}\n".encode(),
        "for-the-helper.txt": content.HELPER_TEXT.encode(),
        "vault-guide.md": guide.encode(),
        "vault-stand-ins.md": fetched["stand-ins"].encode(),
        "vault-copy-password.txt": copy_password.encode(),
        "zao-master-key.age": fetched["key"],
        **fetched["state"],
    }
    return payload, small_files


def _write(payload, small_files, passphrase, repo, work, report):
    """The old kit stays until the new one has passed its check."""
    size = sum(_listing(repo).values())
    if shutil.disk_usage(PLACE.parent).free < size * 1.05 + 2e7:
        raise KitError("The disk is full. Tell the chat to make room, then try again.")
    if size > FAT_LIMIT:
        raise KitError("The copy of the server has grown too large for most sticks. Tell the chat to thin it out.")
    new, old = PLACE.with_name(".kit-new"), PLACE.with_name(".kit-old")
    if old.exists() and not PLACE.exists():
        old.rename(PLACE)  # an earlier run was cut off between its two renames
    shutil.rmtree(new, ignore_errors=True)
    new.mkdir()
    try:
        made = datetime.fromisoformat(payload["made"]).astimezone().strftime("%B %-d, %Y")
        sealed.write_page(new, (HERE / "page.html").read_text(), payload, passphrase, made)
        sealed.write_read_me(new, content.read_me(made))
        sealed.write_kit(new, small_files, repo, passphrase)
        report(4)
        _check(new, passphrase, payload, small_files, repo, work)
        if PLACE.exists():
            PLACE.rename(old)
        new.rename(PLACE)
        shutil.rmtree(old, ignore_errors=True)
    finally:
        shutil.rmtree(new, ignore_errors=True)


def _check(folder, passphrase, payload, small_files, repo, work):
    """Open the finished kit as somebody with the stick would."""
    small, copy = sealed.open_kit(folder, passphrase, work / "check")
    if (sealed.open_page(folder, passphrase) != payload or small != small_files or _listing(copy) != _listing(repo)
            or sources.restic(copy, small["vault-copy-password.txt"].decode().strip("\n"), "check", "--read-data").returncode):
        raise KitError("The finished kit did not pass its check. Try again; an older kit is still as it was.")


def _listing(folder):
    return {str(p.relative_to(folder)): p.stat().st_size for p in folder.rglob("*") if p.is_file()}
