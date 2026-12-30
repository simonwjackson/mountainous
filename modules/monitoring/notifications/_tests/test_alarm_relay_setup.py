"""The setup against a made-up Synapse that fails where the test says."""

import json
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import unquote

SETUP = sys.argv.pop(1)
READER = "@reader:x"


class Server(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def answer(self, code, body):
        self.send_response(code)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def do_GET(self):
        w = self.server.world
        if self.path.endswith("/register"):
            return self.answer(200, {"nonce": "n"})
        return self.answer(200, {"user_id": w.tokens[self.headers["Authorization"][7:]]})

    def do_POST(self):
        w, path = self.server.world, unquote(self.path)
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if any(part in path for part in w.fails):
            return self.answer(500, {"error": "a-secret-answer"})
        if path.endswith("/register"):
            user = f"@{body['username']}:x"
            w.active[user] = body["admin"]
            w.tokens[f"token of {user}"] = user
            return self.answer(200, {"user_id": user, "access_token": f"token of {user}"})
        me = w.tokens[self.headers["Authorization"][7:]]
        if path.endswith("/createRoom"):
            w.rooms.append(f"!r{len(w.rooms)}:x")
            return self.answer(200, {"room_id": w.rooms[-1]})
        if path.startswith("/_synapse/admin/") and not w.active.get(me):
            return self.answer(403, {})
        if "/v1/join/" in path:
            w.joined.append((path.rsplit("/", 1)[1], body["user_id"]))
        if "/deactivate/" in path:
            if path.rsplit("/", 1)[1] not in w.active:
                return self.answer(404, {})
            del w.active[path.rsplit("/", 1)[1]]
        if path.endswith("/override_ratelimit"):
            w.lifted.append((path.split("/")[-2], body))
        return self.answer(200, {})


class World:
    def __init__(self, test):
        self.rooms, self.joined, self.lifted, self.fails = [], [], [], []
        self.active, self.tokens = {}, {}
        self.http = HTTPServer(("127.0.0.1", 0), Server)
        self.http.world = self
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        test.addCleanup(self.http.server_close)
        test.addCleanup(self.http.shutdown)
        folder = tempfile.TemporaryDirectory()
        test.addCleanup(folder.cleanup)
        self.folder = Path(folder.name) / "state"
        self.folder.mkdir()
        self.secret = Path(folder.name) / "secret"
        self.secret.write_text("s\n")

    def run(self, *fails):
        self.fails = fails
        done = subprocess.run([sys.executable, SETUP, f"http://127.0.0.1:{self.http.server_port}", self.secret, self.folder, READER],
                              capture_output=True, text=True, timeout=60)
        assert "a-secret-answer" not in done.stderr and "token of" not in done.stderr, done.stderr
        return done.returncode

    def admins(self):
        return [user for user, admin in self.active.items() if admin]


class Setup(unittest.TestCase):
    def good(self, w):
        self.assertEqual(w.run(), 0)
        self.assertEqual(len(w.rooms), 1)
        self.assertEqual(w.joined[-1], (w.rooms[0], READER))
        self.assertEqual((w.folder / "room").read_text().strip(), w.rooms[0])
        self.assertEqual(w.admins(), [])
        senders = list(w.active)
        self.assertEqual(len(senders), 1)
        self.assertEqual(w.lifted[-1], (senders[0], {"messages_per_second": 0, "burst_count": 0}))
        self.assertEqual((w.folder / "token").read_text().strip(), f"token of {senders[0]}")
        self.assertFalse((w.folder / "helper").exists())

    def test_the_usual_way(self):
        w = World(self)
        self.good(w)
        self.assertEqual(w.run(), 0)
        self.assertEqual((len(w.rooms), len(w.tokens)), (1, 2))

    def test_each_late_failure_leaves_one_room_and_no_admin(self):
        for part in ("/invite", "/_matrix/client/v3/join/", "/admin/v1/join/", "/leave", "/override_ratelimit"):
            with self.subTest(part):
                w = World(self)
                for _ in range(3):
                    self.assertNotEqual(w.run(part), 0)
                    self.assertEqual(w.admins(), [])
                    self.assertFalse((w.folder / "room").exists())
                self.good(w)

    def test_a_helper_that_could_not_be_switched_off_goes_in_the_next_run(self):
        w = World(self)
        self.assertNotEqual(w.run("/deactivate/"), 0)
        self.assertEqual(len(w.admins()), 1)
        self.assertFalse((w.folder / "room").exists())
        self.good(w)

    def test_no_room_no_reader(self):
        w = World(self)
        self.assertNotEqual(w.run("/createRoom"), 0)
        self.assertEqual((w.admins(), w.joined), ([], []))
        self.good(w)


unittest.main()
