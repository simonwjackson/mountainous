"""modules/matrix-bridge-watch.py against real HTTP servers that answer as the
bridges do, with a recording notify program and an ss that prints a listing.

Run: python3 modules/matrix/_tests/test_matrix_bridge_watch.py path/to/matrix-bridge-watch.py
"""

import http.server
import json
import os
from pathlib import Path
import pwd
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest

SCRIPT = None
SECRET = "provisioning-secret-of-the-test"
ME = pwd.getpwuid(os.getuid())
# time.Time{}.UnixMilli() in Go: the bridge never sent a heartbeat.
NEVER = -62135596800000


class Bridge:
    """The provisioning API of a bridge. `answer` is what it says now; None: it is stopped."""

    def __init__(self, path):
        self.path, self.answer, self.asked = path, None, []
        bridge = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                bridge.asked.append(self.path)
                right = self.headers["Authorization"] == f"Bearer {SECRET}" and self.path.startswith(bridge.path + "?")
                body = (bridge.answer if isinstance(bridge.answer, str) else json.dumps(bridge.answer)).encode()
                self.send_response(200 if right and bridge.answer is not None else 500)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()


def says(*events, error=None):
    return {"logins": [{"id": "1", "name": "+1 555 0100", "state": {"state_event": e, "error": error}} for e in events]}


def discord(sent, answered, logged_in=True):
    # `connected` is true in every one of them, as the real bridge has it.
    conn = {"last_heartbeat_sent": sent, "last_heartbeat_ack": answered}
    return {"Discord": {"id": "1", "logged_in": logged_in, "connected": True, "conn": conn}, "mxid": "@simon:x"}


def ago(seconds):
    return int((time.time() - seconds) * 1000)


def connection(received, uid=None, peer="198.51.100.7:443", inode=77):
    owner = ME.pw_uid if uid is None else uid
    return (
        f"0      0      10.0.0.110:43098      {peer} timer:(keepalive,4.376sec,0) uid:{owner} ino:{inode} sk:3025 <->\n"
        f"\t ts sack bbr wscale:7,10 rto:220 bytes_sent:12036 bytes_received:{received} segs_out:132 lastsnd:9 lastrcv:9\n"
    )


ALIVE = (connection(1000), connection(1040))


class Watch(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.calls, self.broken = self.root / "calls", self.root / "notify-is-broken"
        self.program("notify", f'[ -e {self.broken} ] && exit 1\nprintf "%s\\n" "$*" >>{self.calls}\necho seq-1')
        # The first call of a run shows the first listing, the second the second.
        self.program("ss", 'cd "$(dirname "$0")"; if [ -e seen ]; then rm seen; cat second; else touch seen; cat first; fi')
        (self.root / "secrets").mkdir()
        self.network(*ALIVE)
        self.v3, self.legacy = Bridge("/_matrix/provision/v3/whoami"), Bridge("/_matrix/provision/v1/ping")
        self.addCleanup(self.v3.close)
        self.addCleanup(self.legacy.close)
        self.v3.answer, self.legacy.answer = says("CONNECTED"), discord(ago(20), ago(20))

    def program(self, name, text):
        path = self.root / name
        path.write_text(f"#!{shutil.which('bash')}\n{text}\n")
        path.chmod(0o755)

    def network(self, first, second):
        (self.root / "first").write_text(first)
        (self.root / "second").write_text(second)

    def look(self, code=0):
        """One run; the notifications it sent."""
        self.calls.write_text("")
        bridges = [
            {"name": n, "title": t, "api": a, "url": b.url, "user": ME.pw_name, "unit": f"mautrix-{n}"}
            for n, t, a, b in [("teams", "Teams", "v3", self.v3), ("discord", "Discord", "legacy", self.legacy)]
        ]
        for b in bridges:
            (self.root / "secrets" / b["name"]).write_text(SECRET + "\n")
        config = self.root / "config.json"
        config.write_text(json.dumps({"user": "@simon:x", "host": "yari", "bridges": bridges}))
        run = subprocess.run(
            [sys.executable, SCRIPT, "--config", config, "--secrets", self.root / "secrets", "--state", self.root / "state",
             "--gap", "0", "--notify", self.root / "notify", "--ss", self.root / "ss"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(run.returncode, code, run.stderr)
        self.output = run.stdout + run.stderr
        self.assertNotIn(SECRET, self.output)
        self.assertNotIn("555 0100", self.output)
        return self.calls.read_text().splitlines()

    def later(self, minutes):
        """Moves every outage into the past."""
        state = json.loads((self.root / "state").read_text())
        for record in state.values():
            record["since"] -= 60 * minutes if record["since"] else 0
        (self.root / "state").write_text(json.dumps(state))

    def test_an_outage_is_told_once_after_half_an_hour_and_once_when_it_is_over(self):
        self.assertEqual(self.look(), [])
        self.v3.answer = says("TRANSIENT_DISCONNECT", error="msteams-connect-retry")
        self.assertEqual(self.look(), [])
        self.later(29)
        self.assertEqual(self.look(), [])
        self.later(1)
        told = self.look()
        self.assertEqual(len(told), 1)
        self.assertIn("--name matrix-bridges-yari --summary Teams is not connected", told[0])
        self.assertIn("for 30 minutes (TRANSIENT_DISCONNECT msteams-connect-retry). On yari: journalctl -u mautrix-teams.", told[0])
        self.later(600)
        self.assertEqual(self.look(), [])
        self.v3.answer = says("CONNECTED")
        back = self.look()
        self.assertEqual(len(back), 2)
        self.assertIn("--summary Teams is connected again", back[0])
        self.assertEqual(back[1], "clear seq-1")
        self.assertEqual(self.look(), [])

    def test_a_short_outage_is_not_told(self):
        self.look()
        self.v3.answer = says("CONNECTING")
        self.look()
        self.later(25)
        self.v3.answer = says("CONNECTED")
        self.assertEqual(self.look(), [])
        self.v3.answer = says("CONNECTING")
        self.assertEqual(self.look(), [])
        self.later(25)
        self.assertEqual(self.look(), [])

    def test_the_refused_discord_of_23_december_counts_as_lost(self):
        """Discord answered 403 to every try, and the API said connected: true."""
        self.look()
        self.legacy.answer = discord(sent=NEVER, answered=ago(2))
        self.look()
        self.assertIn("discord: down (no heartbeat sent)", self.output)
        self.later(30)
        self.assertIn("--summary Discord is not connected", self.look()[0])
        # A restart that is refused again is no news.
        self.legacy.answer = discord(sent=NEVER, answered=ago(0))
        self.assertEqual(self.look(), [])
        self.legacy.answer = discord(sent=ago(1), answered=ago(1))
        self.assertIn("--summary Discord is connected again", self.look()[0])

    def test_a_discord_whose_heartbeats_stopped_counts_as_lost(self):
        for sent, answered, why in [(20, 400, "no heartbeat answered for 40"), (400, 400, "no heartbeat sent for 40")]:
            self.legacy.answer = discord(ago(sent), ago(answered))
            self.look()
            self.assertIn(f"discord: down ({why}", self.output)

    def test_a_bridge_that_says_connected_without_a_live_connection_counts_as_lost(self):
        """mautrix-teams never takes its CONNECTED back while it reconnects."""
        lost = {
            "no connection": ("", ""),
            "a silent one": (connection(1000), connection(1000)),
            "a new one for each try": (connection(1000, inode=1), connection(9000, inode=2)),
            "one to this machine": (connection(1, peer="127.0.0.1:8008"), connection(9, peer="127.0.0.1:8008")),
            "one to this machine, IPv6": (connection(1, peer="[::ffff:127.0.0.1]:8008"), connection(9, peer="[::ffff:127.0.0.1]:8008")),
            "another user's": (connection(1, uid=ME.pw_uid + 1), connection(9, uid=ME.pw_uid + 1)),
        }
        for name, listings in lost.items():
            with self.subTest(name):
                self.network(*listings)
                self.look()
                self.assertIn("teams: down (nothing comes in from the network)", self.output)
        self.network(connection(5, inode=1) + connection(1000), connection(5, inode=1) + connection(1040))
        self.look()
        self.assertIn("teams: up", self.output)

    def test_signed_out_says_so(self):
        self.look()
        self.v3.answer, self.legacy.answer = says("CONNECTED", "BAD_CREDENTIALS"), discord(ago(9), ago(9), logged_in=False)
        self.look()
        self.later(30)
        told = self.look()
        self.assertIn("--summary Teams is signed out", told[0])
        self.assertIn("Sign in again.", told[0])
        self.assertIn("--summary Discord is signed out", told[1])

    def test_what_was_out_before_the_first_look_is_known(self):
        self.v3.answer = says("BAD_CREDENTIALS", error="linkedin-no-auth")
        self.look()
        self.later(6000)
        self.assertEqual(self.look(), [])
        self.v3.answer = says("CONNECTED")
        self.assertIn("connected again", self.look()[0])

    def test_a_service_without_an_account_is_quiet_until_he_signs_in(self):
        self.v3.answer = {"logins": []}
        self.look()
        self.later(6000)
        self.assertEqual(self.look(), [])
        self.v3.answer = says("CONNECTED")
        self.assertEqual(self.look(), [])
        self.v3.answer = {"logins": []}
        self.look()
        self.later(30)
        self.assertIn("Teams is signed out", self.look()[0])

    def test_a_stopped_or_broken_bridge_counts_as_lost(self):
        self.look()
        for answer in (None, "not json", [], {"logins": [7]}, {"logins": [{"state": {"state_event": "https://secret.example/?a=b"}}]}):
            self.v3.answer = answer
            self.look()
            self.assertIn("teams: down", self.output)
            self.assertNotIn("secret.example", self.output)
        self.later(30)
        self.assertIn("Teams is not connected", self.look()[0])

    def test_a_notification_that_did_not_leave_is_sent_again(self):
        self.look()
        self.v3.answer = None
        self.look()
        self.later(30)
        self.broken.touch()
        self.assertEqual(self.look(code=1), [])
        self.broken.unlink()
        self.assertEqual(len(self.look()), 1)
        self.v3.answer = says("CONNECTED")
        self.broken.touch()
        self.assertEqual(self.look(code=1), [])
        self.broken.unlink()
        self.assertIn("connected again", self.look()[0])

    def test_a_lost_state_file_starts_anew(self):
        (self.root / "state").write_text("{")
        self.v3.answer = None
        self.assertEqual(self.look(), [])


if __name__ == "__main__":
    SCRIPT = sys.argv.pop(1)
    unittest.main()
