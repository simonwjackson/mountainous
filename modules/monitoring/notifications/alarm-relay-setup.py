"""Makes the room for the alarms, once: the sender's account, the room, and its reader in it.

    alarm-relay-setup SYNAPSE SECRET_FILE FOLDER READER

The reader's app shows only rooms that he is in, no invitations. So a passing admin
account puts him in and lifts the server's limit for the sender. It is switched off at
the end of every run, also of one that failed. The relay keeps an account without rights.

Each step is kept in FOLDER, so a run after a failure goes on with the same account and
the same room: token, made (the room), helper (an admin account that may still work).
`room` comes last. The relay starts when it is there.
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
domain = reader.split(":", 1)[1]


class Refused(Exception):
    pass


def quote(text):
    return urllib.parse.quote(text, safe="")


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
        raise Refused(f"{method} {path.split('?')[0]}: HTTP {error.code}") from None
    except (urllib.error.URLError, TimeoutError, ValueError) as error:
        raise Refused(f"{method} {path.split('?')[0]}: {type(error).__name__}") from None


def account(name, admin):
    """A new account with a password that nobody knows. Returns its token."""
    nonce, password = ask("GET", "/_synapse/admin/v1/register")["nonce"], secrets.token_urlsafe(32)
    said = "\0".join([nonce, name, password, "admin" if admin else "notadmin"]).encode()
    mac = hmac.new(secret_file.read_text().strip().encode(), said, hashlib.sha1).hexdigest()
    return ask("POST", "/_synapse/admin/v1/register", {
        "nonce": nonce, "username": name, "displayname": "Alarms", "password": password, "admin": admin, "mac": mac})["access_token"]


def kept(name):
    path = folder / name
    return path.read_text().strip() if path.exists() else None


def keep(name, text):
    new = folder / f"{name}.new"
    new.touch(mode=0o600)
    new.write_text(text + "\n")
    os.replace(new, folder / name)


def off(user, token):
    ask("POST", f"/_synapse/admin/v1/deactivate/{quote(user)}", {"erase": True}, token)


def main():
    if kept("room"):
        return
    sender = kept("token")
    if not sender:
        sender = account(f"alarms-{secrets.token_hex(3)}", False)
        keep("token", sender)
    room = kept("made")
    if not room:
        room = ask("POST", "/_matrix/client/v3/createRoom", {
            "name": "Alarms", "preset": "private_chat", "is_direct": True, "invite": [reader]}, sender)["room_id"]
        keep("made", room)

    left = kept("helper")  # by a run that was killed
    name = f"alarms-setup-{secrets.token_hex(3)}"
    helper = f"@{name}:{domain}"
    keep("helper", " ".join([*(left or "").split(), helper]))
    token = account(name, True)
    try:
        ask("POST", f"/_matrix/client/v3/rooms/{quote(room)}/invite", {"user_id": helper}, sender)
        ask("POST", f"/_matrix/client/v3/join/{quote(room)}", {}, token)
        ask("POST", f"/_synapse/admin/v1/join/{quote(room)}", {"user_id": reader}, token)
        ask("POST", f"/_matrix/client/v3/rooms/{quote(room)}/leave", {}, token)
        # Ten alarms at once and then one in 5 s is Synapse's limit. The relay has its own.
        me = ask("GET", "/_matrix/client/v3/account/whoami", None, sender)["user_id"]
        ask("POST", f"/_synapse/admin/v1/users/{quote(me)}/override_ratelimit", {"messages_per_second": 0, "burst_count": 0}, token)
    finally:
        for old in (left or "").split():
            try:
                off(old, token)
            except Refused as error:
                print(f"an older helper: {error}", file=sys.stderr)  # it may never have been made
        off(helper, token)
        (folder / "helper").unlink()
    keep("room", room)
    print("the room is there")


try:
    main()
except Refused as error:
    sys.exit(f"alarm-relay-setup: {error}")
