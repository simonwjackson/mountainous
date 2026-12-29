"""Makes or renews the emergency kit. Start it with ./make-kit; README.md says the rest."""

import ctypes
import json
import os
import resource
import secrets
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

import content
import sealed
import sources
from sources import KitError
from terminal import ask, heading, hidden, hidden_lines, hidden_twice, say, show_once, tidy_passphrase

HERE = Path(__file__).resolve().parent
SOURCES = Path(os.environ.get("KIT_SOURCES", HERE / "sources"))
HOME_KIT = Path.home() / "kit"
WORDS_IN_PASSPHRASE = 7  # of 2048 words: 77 bits
SHORT_PASSPHRASE = 20
FAT_LIMIT = 4 * 1024**3 - 1


def short(path):
    return str(path).replace(str(Path.home()), "~", 1)


def when(moment):
    return moment.astimezone().strftime("%B %-d, %Y, %-I:%M %p")


def size_text(size):
    return f"{size / 1e9:.1f} GB" if size >= 1e9 else f"{max(size / 1e6, 0.1):.1f} MB"


# --- keep secrets out of dumps and off the disk ---------------------------------

def guard_memory():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    disk_swap = [line for line in Path("/proc/swaps").read_text().splitlines()[1:] if "zram" not in line]
    group = Path("/proc/self/cgroup").read_text().strip().rpartition("::")[2]
    limit = Path(f"/sys/fs/cgroup{group}/memory.swap.max")
    if disk_swap and not (limit.exists() and limit.read_text().strip() == "0"):
        raise KitError("This computer may move memory to its disk, and then your passwords too. Start the tool with ./run, which forbids that.")
    PR_SET_DUMPABLE = 4
    ctypes.CDLL(None).prctl(PR_SET_DUMPABLE, 0, 0, 0, 0)


# --- where the kit goes ---------------------------------------------------------

def usb_sticks():
    try:
        out = subprocess.run(["lsblk", "--json", "-o", "LABEL,SIZE,RM,TRAN,MOUNTPOINTS"], capture_output=True, text=True).stdout
        disks = json.loads(out)["blockdevices"]
    except (OSError, ValueError):
        return []
    found = []
    for disk in disks:
        if not (disk["rm"] or disk["tran"] == "usb"):
            continue
        for part in [disk, *disk.get("children", [])]:
            for mount in filter(None, part["mountpoints"]):
                if os.access(mount, os.W_OK):
                    found.append((f"USB stick {part['label'] or ''} ({part['size']})", Path(mount) / "emergency-kit"))
    return found


def is_kit(folder):
    return (folder / sealed.PAGE).is_file() and (folder / sealed.KIT).is_file()


def choose_place():
    heading("Where should the kit go?")
    sticks = usb_sticks()
    say(f"Enter: the folder {short(HOME_KIT)} on this computer")
    for number, (name, _) in enumerate(sticks, 1):
        say(f"{number}: {name}")
    if not sticks:
        say("(I see no USB stick on this computer. You can copy the folder to one later.)")
    while True:
        answer = ask("Press Enter" + (", or type a number" if sticks else "") + ", or type another folder")
        if not answer:
            return HOME_KIT
        if answer.isdigit() and 0 < int(answer) <= len(sticks):
            return sticks[int(answer) - 1][1]
        place = Path(answer).expanduser()
        if not place.is_absolute():
            say("Type the whole path, starting with /.")
        elif place.exists() and not is_kit(place) and (not place.is_dir() or any(place.iterdir())):
            say("Something else is in there. Choose an empty or a new folder.")
        elif not place.parent.is_dir():
            say(f"{place.parent} does not exist.")
        else:
            return place


# --- the questions --------------------------------------------------------------

def new_passphrase():
    heading("The kit's passphrase")
    say("Whoever has the stick and this passphrase can read everything in it.")
    made = None
    if ask("Press Enter to type one that you both know, or type n for a new one from me").lower().startswith("n"):
        words = (HERE / "words.txt").read_text().split()
        made = " ".join(secrets.choice(words) for _ in range(WORDS_IN_PASSPHRASE))
    while True:
        if made:
            show_once(made)
        typed = tidy_passphrase(hidden("Type the passphrase"))
        if not typed:
            say("The kit needs a passphrase.")
        elif tidy_passphrase(hidden("Once more, the same")) != typed:
            say("Those two were not the same. Try again.")
        elif made and typed != made:
            say("That is not the one I made. Look at it once more.")
        elif len(typed) < SHORT_PASSPHRASE and ask(
                "That is short: a finder of the stick could guess it. Type yes to use it, or Enter for another").lower() != "yes":
            continue
        else:
            return typed


def ask_group(group, answers):
    heading(group.title)
    kept = answers[group.id]
    for field in group.fields:
        empty = "Enter keeps what is there; a single - removes it" if kept[field.id] else "Enter leaves it empty"
        prompt = f"{field.prompt}\n{empty}."
        if field.kind == content.CODES:
            typed = hidden_lines(prompt)
        elif field.kind == content.SECRET:
            typed = hidden_twice(prompt)
        else:
            typed = ask(prompt)
        if typed in ("-", ["-"]):
            kept[field.id] = [] if field.kind == content.CODES else ""
        elif typed:
            kept[field.id] = typed


def state_of(answers, group):
    empty = content.missing(answers, group)
    return "empty: " + ", ".join(f.label for f in empty) if empty else "complete"


def change_some(answers):
    """Renewing: what he typed before stays, unless he picks a part."""
    while True:
        heading("What you typed before")
        for number, group in enumerate(content.GROUPS, 1):
            say(f"{number}: {group.title} ({state_of(answers, group)})")
        answer = ask("Press Enter to keep all this, or type a number to change that part")
        if not answer:
            return
        if answer.isdigit() and 0 < int(answer) <= len(content.GROUPS):
            ask_group(content.GROUPS[int(answer) - 1], answers)


def open_older(place):
    """The answers and passphrase of the kit that is there already, or of the one in ~/kit."""
    older = next((p for p in (place, HOME_KIT) if is_kit(p)), None)
    if not older:
        return None
    heading("Renew your kit")
    say(f"There is a kit in {short(older)}. I keep what you typed for it and fetch the rest again.")
    while True:
        passphrase = tidy_passphrase(hidden("Type its passphrase"))
        say("Opening it...")
        if passphrase and (payload := sealed.open_page(older, passphrase)):
            return content.with_kept(payload["answers"]), passphrase
        say("That did not open it. Try again, or press Ctrl and C to stop.")


# --- fetch, make, check -----------------------------------------------------------

def fetch(work):
    heading("Fetching")
    say("The locked main key and the restore guide...")
    fetched = {"key": sources.main_key(SOURCES), "guide": sources.guide(SOURCES)}
    say("The copy of the vault and its password...")
    fetched["password"] = sources.vault_password(SOURCES)
    fetched["repo"] = work / "repo"
    sources.vault_repo(SOURCES, fetched["repo"])
    fetched["newest"] = sources.newest_copy(fetched["repo"], fetched["password"])
    say(f"All here. The newest copy of the vault is from {when(fetched['newest'])}.")
    if datetime.now(timezone.utc) - fetched["newest"] > timedelta(days=2):
        say("That is more than two days old. The kit will work, but ask in the chat why no newer copy came.")
    return fetched


def compose(answers, fetched, made):
    groups, first = content.display_groups(answers), content.first_page(answers)
    guide = fetched["guide"]
    payload = {
        "version": 1, "made": made.isoformat(), "vaultCopy": fetched["newest"].isoformat(),
        "answers": answers, "first": first, "groups": groups, "helperText": content.HELPER_TEXT,
        "files": {
            "vault-guide.md": {"label": "the restore guide", "text": guide},
            "vault-copy-password.txt": {"label": "the password of the vault’s copy", "text": fetched["password"] + "\n"},
            "zao-master-key.age": {"label": "Simon’s locked main key", "base64": sealed.base64.b64encode(fetched["key"]).decode()},
        },
    }
    small_files = {
        "first-page.txt": content.first_page_text(first).encode(),
        "sign-ins.txt": content.sign_ins_text(groups).encode(),
        "for-the-helper.txt": content.HELPER_TEXT.encode(),
        "vault-guide.md": guide.encode(),
        "vault-copy-password.txt": fetched["password"].encode() + b"\n",
        "zao-master-key.age": fetched["key"],
    }
    return payload, small_files


def listing(folder):
    return {str(p.relative_to(folder)): p.stat().st_size for p in folder.rglob("*") if p.is_file()}


def check(folder, passphrase, payload, small_files, repo, work):
    say("Opening the finished kit with your passphrase...")
    if sealed.open_page(folder, passphrase) != payload:
        raise KitError("The page in the kit does not hold what it should.")
    say("  ok: the page opens and holds your sign-ins")
    target = work / "check"
    shutil.rmtree(target, ignore_errors=True)
    small, copy = sealed.open_kit(folder, passphrase, target)
    if small != small_files or listing(copy) != listing(repo):
        raise KitError("kit.age does not hold what it should.")
    say("  ok: kit.age opens and holds every file")
    password = small["vault-copy-password.txt"].decode().strip("\n")
    if sources.restic(copy, password, "check", "--read-data").returncode:
        raise KitError("The copy of the vault in the kit is damaged (restic check).")
    say(f"  ok: the copy of the vault is whole; the newest is from {when(sources.newest_copy(copy, password))}")
    shutil.rmtree(target)


def aside(place, what):
    return place.with_name(f".{place.name}-{what}")


def make(place, answers, passphrase, fetched, work):
    """The old kit stays until the new one has passed its check."""
    heading("Making the kit")
    size = sum(listing(fetched["repo"]).values())
    if size > FAT_LIMIT:
        say("The copy is larger than 4 GB. The stick must be formatted as exFAT, not FAT32.")
    if shutil.disk_usage(place.parent).free < size * 1.05 + 5e6:
        raise KitError(f"There is not enough room: the kit needs {size_text(size * 1.05 + 5e6)} free.")
    made = datetime.now(timezone.utc).replace(microsecond=0)
    payload, small_files = compose(answers, fetched, made)
    new, old = aside(place, "new"), aside(place, "old")
    shutil.rmtree(new, ignore_errors=True)
    new.mkdir(mode=0o700)
    try:
        made_text = made.astimezone().strftime("%B %-d, %Y")
        sealed.write_page(new, (HERE / "page.html").read_text(), payload, passphrase, made_text)
        sealed.write_read_me(new, content.read_me(made_text))
        sealed.write_kit(new, small_files, fetched["repo"], passphrase)
        check(new, passphrase, payload, small_files, fetched["repo"], work)
        if place.exists():
            place.rename(old)
        new.rename(place)
        shutil.rmtree(old, ignore_errors=True)
    finally:
        shutil.rmtree(new, ignore_errors=True)


def finish(place, answers):
    heading("The kit is ready")
    say(f"It is in {short(place)} and takes {size_text(sum(listing(place).values()))}.")
    gaps = [(g, f) for g in content.GROUPS for f in content.missing(answers, g)]
    if gaps:
        say("\nStill empty:")
        for group, field in gaps:
            say(f"  {group.title}: {field.label}" + (" (only if it is on)" if field.only_if_used else ""))
        say("Run this again when you have them. It keeps the rest.")
    else:
        say("Nothing is missing.")
    say("\nNow open OPEN-ME.html in that folder yourself once, and compare the sign-ins. "
        "Then copy the whole folder to the stick, if it is not on one yet.")


def run():
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise KitError("This tool needs a terminal window.")
    guard_memory()
    os.umask(0o077)
    heading("Emergency kit")
    say("This makes one folder for a USB stick. With it and the passphrase, you or Laure get back into your passwords.")
    place = choose_place()
    if aside(place, "old").exists() and not place.exists():
        aside(place, "old").rename(place)  # an earlier run was cut off between its two renames
    older = open_older(place)
    cache = Path.home() / ".cache"
    cache.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="emergency-kit-", dir=cache) as folder:
        work = Path(folder)
        fetched = fetch(work)
        if older:
            answers, passphrase = older
            change_some(answers)
            if ask("Press Enter to keep the same passphrase, or type n for another").lower().startswith("n"):
                passphrase = new_passphrase()
        else:
            answers, passphrase = content.empty_answers(), new_passphrase()
            say("\nNow the sign-ins. Every answer may stay empty.")
            for group in content.GROUPS:
                ask_group(group, answers)
        while True:
            try:
                make(place, answers, passphrase, fetched, work)
                break
            except (KitError, OSError) as error:
                say(f"\nThat did not work: {error}")
                if ask("Press Enter to try again, or type s to stop").lower().startswith("s"):
                    raise KitError("No kit was made. An older kit is as it was.") from None
    finish(place, answers)


def main():
    try:
        run()
    except KitError as error:
        say(f"\n{error}")
        return 1
    except (KeyboardInterrupt, EOFError):
        say("\nStopped. No kit was made, and an older kit is as it was.")
        return 1
    except Exception as error:  # a traceback could show what was typed
        say(f"\nThe tool broke ({type(error).__name__}). No kit was made. Tell the chat.")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
