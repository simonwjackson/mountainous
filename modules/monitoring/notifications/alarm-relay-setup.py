"""Makes the room for the alarms, once: the sender's account, the room, and its reader in it.

    alarm-relay-setup SYNAPSE SECRET_FILE FOLDER READER

The reader's app shows only rooms that he is in, no invitations. So a passing admin
account puts him in and is switched off again. The relay itself keeps an account
without rights. What it writes to FOLDER: token, room.
"""

import hashlib
import hmac
import json
import os
import secrets
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

server, secret_file, folder, reader = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]
quote = lambda text: urllib.parse.quote(text, safe="")


def ask(method, path, body=None, token=None):
    request = urllib.request.Request(server + path, method=method, data=None if body is None else json.dumps(body).encode())
    request.add_header("Content-Type", "application/json")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            return json.load(answer)
    except urllib.error.HTTPError as error:
        # Never the answer itself: it could hold a token.
        sys.exit(f"{method} {path.split('?')[0]}: HTTP {error.code}")


def account(name, admin):
    """A new account with a password that nobody knows. Returns its id and token."""
    nonce, password = ask("GET", "/_synapse/admin/v1/register")["nonce"], secrets.token_urlsafe(32)
    said = "\0".join([nonce, name, password, "admin" if admin else "notadmin"]).encode()
    mac = hmac.new(secret_file.read_text().strip().encode(), said, hashlib.sha1).hexdigest()
    made = ask("POST", "/_synapse/admin/v1/register", {
        "nonce": nonce, "username": name, "displayname": "Alarms", "password": password, "admin": admin, "mac": mac})
    return made["user_id"], made["access_token"]


def write(name, text):
    new = folder / f"{name}.new"
    new.touch(mode=0o600)
    new.write_text(text + "\n")
    os.replace(new, folder / name)


if (folder / "room").exists():
    sys.exit(0)
# Names that are free also after a run that broke off.
mark = secrets.token_hex(3)
sender, sender_token = account(f"alarms-{mark}", False)
helper, helper_token = account(f"alarms-setup-{mark}", True)
room = ask("POST", "/_matrix/client/v3/createRoom", {
    "name": "Alarms", "preset": "private_chat", "is_direct": True, "invite": [reader, helper]}, sender_token)["room_id"]
ask("POST", f"/_matrix/client/v3/join/{quote(room)}", {}, helper_token)
ask("POST", f"/_synapse/admin/v1/join/{quote(room)}", {"user_id": reader}, helper_token)
ask("POST", f"/_matrix/client/v3/rooms/{quote(room)}/leave", {}, helper_token)
ask("POST", f"/_synapse/admin/v1/deactivate/{quote(helper)}", {"erase": True}, helper_token)
write("token", sender_token)
write("room", room)
print("the room is there")
