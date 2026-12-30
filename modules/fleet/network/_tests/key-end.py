"""key-end.py against a made-up Tailscale on this machine. key-end.py KEY-END.PY"""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

PROGRAM = sys.argv.pop(1)


class Tailscale(BaseHTTPRequestHandler):
    def do_GET(self):
        self.answer({"devices": self.server.nodes})

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/oauth/token":
            return self.answer({"access_token": "made-up", "scope": "made-up"})
        node = next(n for n in self.server.nodes if self.path == f"/device/{n['id']}/key")
        node["keyExpiryDisabled"] = json.loads(body)["keyExpiryDisabled"]
        self.server.changed.append(node["name"].split(".")[0])
        self.answer({})

    def answer(self, what):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(what).encode())

    def log_message(self, *_):
        pass


def node(name, expires, off, **more):
    return {"id": name, "name": f"{name}.net.ts.net", "addresses": ["100.64.0.1"], "nodeKey": "made-up", "expires": expires, "keyExpiryDisabled": off} | more


class Switch(unittest.TestCase):
    def setUp(self):
        self.server = HTTPServer(("127.0.0.1", 0), Tailscale)
        self.server.changed = []
        self.server.nodes = [
            node("one", "2999-01-01T00:00:00Z", False),
            node("two", "2999-01-01T00:00:00Z", True),
            node("over", "2001-01-01T00:00:00Z", True),
            node("no-day", "", True),
            node("tagged", "2999-01-01T00:00:00Z", True, tags=["tag:x"]),
        ]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        for name in ("id", "secret"):
            (Path(folder.name) / f"tailscale-oauth-{name}").write_text("made-up")
        self.env = os.environ | {"KEY_END_API": f"http://127.0.0.1:{self.server.server_port}", "KEY_END_SECRETS": folder.name}

    def run_it(self, *words):
        """Whether it ended well, and what it changed."""
        self.server.changed.clear()
        ran = subprocess.run([sys.executable, PROGRAM, *words], env=self.env, capture_output=True, text=True)
        self.said = ran.stdout + ran.stderr
        return ran.returncode == 0, list(self.server.changed)

    def test_off_and_on_again(self):
        self.assertEqual(self.run_it("off", "one"), (True, ["one"]))
        self.assertEqual(self.run_it("on", "one", "two"), (True, ["one", "two"]))
        self.assertEqual(self.run_it("look", "one", "over"), (True, []))

    def test_a_wrong_name_changes_nothing(self):
        self.assertEqual(self.run_it("off", "one", "typo"), (False, []))
        self.assertEqual(self.run_it("off", "one", "tagged"), (False, []))

    def test_on_after_the_old_day(self):
        for late in ("over", "no-day"):
            self.assertEqual(self.run_it("on", "two", late), (False, []))
            self.assertIn(f"STOP {late}: the old day is over", self.said)
        self.assertEqual(self.run_it("on", "over", "--ends-now"), (True, ["over"]))

    def test_words_that_mean_nothing(self):
        for words in ([], ["off"], ["on", "--ends-now"], ["off", "one", "--ends-now"], ["on", "one", "--end-now"]):
            self.assertEqual(self.run_it(*words), (False, []))


unittest.main()
