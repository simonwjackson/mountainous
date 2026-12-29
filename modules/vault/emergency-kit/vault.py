"""Everything in Simon's Bitwarden vault, fetched with bw and held in memory only."""

import json
import subprocess
import threading
from pathlib import Path

from sources import KitError

LONGEST = 240  # seconds; the export of 1,300 items takes about 8

INSIDE = Path(__file__).resolve().with_name("vault_inside.py")
# A tmpfs in a namespace of its own: no other program sees bw's folder, and the kernel
# drops it with the last process, also when this tool is killed.
PRIVATE = ["unshare", "--user", "--map-root-user", "--mount", "--pid", "--fork", "--kill-child", "--mount-proc",
           "sh", "-c", 'mount -t tmpfs -o mode=700,size=512m vault "$1" && cd "$1" && exec kit-python -I "$2"', "sh"]


class WrongPassword(Exception):
    pass


class NeedsCode(Exception):
    """Two-step login is on. `again` is true when a code was given and refused."""

    def __init__(self, again):
        self.again = again


def _refused(error):
    if error == "password":
        return WrongPassword()
    if error in ("two-step", "code"):
        return NeedsCode(again=error == "code")
    if error == "server":
        return KitError("Your Bitwarden server does not answer. Check that it runs, then try again.")
    return KitError("Bitwarden gave no passwords. Try again; if it happens twice, tell the chat “bw”.")


def fetch(server, email, password, code, folder, signed_in):
    """`folder` is an empty folder to mount over; nothing is written to it outside the namespace."""
    process = subprocess.Popen([*PRIVATE, folder, INSIDE], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, text=True)
    too_long = threading.Timer(LONGEST, process.kill)
    too_long.daemon = True
    too_long.start()
    with process:
        json.dump({"server": server, "email": email, "password": password, "code": code}, process.stdin)
        process.stdin.write("\n")
        process.stdin.flush()  # and left open: closing it would end the work
        for line in process.stdout:
            message = json.loads(line)
            if "error" in message:
                raise _refused(message["error"])
            if "export" in message:
                return message["export"], _merged(message["export"]["items"], message["items"])
            signed_in()
    too_long.cancel()
    raise _refused("bw")


def _merged(exported, listed):
    """The export leaves out items shared through an organization; the list has them."""
    known = {item["id"] for item in exported}
    files = {item["id"]: [a["fileName"] for a in item["attachments"]] for item in listed if item.get("attachments")}
    items = [*exported, *(item for item in listed if item["id"] not in known)]
    return [{**item, "passwordHistory": None, "files": files.get(item["id"], [])} for item in items]
