"""modules/vault/vault-watch.py against a real HTTP server that answers as
Vaultwarden and GitHub do, with a notify program that records.

Run: python3 modules/vault/_tests/test_vault_watch.py path/to/vault-watch.py
"""

import http.server
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest

SCRIPT = None
HOUR = 3600


class Vault:
    def __init__(self):
        self.up, self.open, self.runs, self.newest, self.asked = True, False, "1.38.0", "1.38.0", 0
        vault = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def answer(self, status, body):
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                if self.path == "/api/version":
                    self.answer(200 if vault.up else 502, vault.runs)
                elif vault.newest:
                    self.answer(200, {"tag_name": vault.newest})
                else:
                    self.answer(403, {})

            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                vault.asked += 1
                self.answer(200 if vault.open else 400, "token" if vault.open else {})

            def log_message(self, *_):
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


class Watch(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.vault = Vault()
        self.state, self.sent = self.root / "state.json", self.root / "sent"
        self.sent.touch()
        self.notify = self.root / "notify"
        self.notify.write_text(
            f'#!{shutil.which("bash")}\n[ -e {self.root}/broken ] && exit 1\n'
            f'if [ "$1" = send ]; then echo "$5" >>{self.sent}; echo agent-1; else echo "clear $2" >>{self.sent}; fi\n'
        )
        self.notify.chmod(0o755)

    def tearDown(self):
        self.vault.server.shutdown()
        self.vault.server.server_close()
        shutil.rmtree(self.root)

    def run_once(self, *extra, status=0):
        command = [sys.executable, SCRIPT, "--url", self.vault.url, "--host", "home", "--releases",
                   self.vault.url + "/newest", "--state", self.state, "--notify", self.notify, *extra]
        result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, status, result.stderr)
        news = self.sent.read_text().splitlines()
        self.sent.write_text("")
        return news

    def later(self, seconds):
        """Let time pass: everything in the state happened that much earlier."""
        state = json.loads(self.state.read_text())
        for key in ("asked", "answered"):
            state[key] -= seconds
        for trouble in state["troubles"].values():
            trouble["since"] -= seconds
            trouble["told"] -= seconds if trouble["told"] else 0
        self.state.write_text(json.dumps(state))

    def test_a_healthy_vault_is_no_news(self):
        self.assertEqual(self.run_once(), [])
        self.assertEqual(self.run_once(), [])
        self.assertEqual(self.vault.asked, 1, "sign-up is asked about at every look")

    def test_a_short_outage_is_no_news(self):
        self.vault.up = False
        self.assertEqual(self.run_once(), [])
        self.vault.up = True
        self.assertEqual(self.run_once(), [])

    def test_a_long_outage_is_told_once_and_its_end(self):
        self.vault.up = False
        self.run_once()
        self.later(16 * 60)
        self.assertEqual(self.run_once(), ["The password vault is down"])
        self.later(HOUR)
        self.assertEqual(self.run_once(), [])
        self.vault.up = True
        self.assertEqual(self.run_once(), ["The password vault is back", "clear agent-1"])

    def test_an_open_vault_is_told_at_once(self):
        self.vault.open = True
        self.assertEqual(self.run_once(), ["The password vault is open to strangers"])
        self.vault.open = False
        self.later(7 * HOUR)
        self.assertEqual(self.run_once(), ["clear agent-1"])

    def test_a_new_release_is_told_each_week_until_it_runs(self):
        self.vault.newest = "1.39.0"
        self.assertEqual(self.run_once(), ["The password vault needs an update"])
        self.later(7 * HOUR)
        self.assertEqual(self.run_once(), [])
        self.vault.newest = "1.39.1"
        self.later(7 * HOUR)
        self.assertEqual(self.run_once(), ["The password vault needs an update", "clear agent-1"])
        self.later(8 * 24 * HOUR)
        self.assertEqual(self.run_once(), ["The password vault needs an update", "clear agent-1"])
        self.vault.runs = "1.39.1"
        self.later(7 * HOUR)
        self.assertEqual(self.run_once(), ["clear agent-1"])

    def test_1_100_is_newer_than_1_38(self):
        self.vault.newest = "1.100.0"
        self.assertEqual(self.run_once(), ["The password vault needs an update"])

    def test_a_week_without_an_answer_about_releases_is_told(self):
        self.vault.newest = None
        self.assertEqual(self.run_once(), [])
        self.later(8 * 24 * HOUR)
        self.assertEqual(self.run_once(), ["Nobody watches for vault updates"])

    def test_a_message_that_did_not_go_out_is_tried_again(self):
        self.vault.newest = "1.39.0"
        (self.root / "broken").touch()
        self.assertEqual(self.run_once(status=1), [])
        (self.root / "broken").unlink()
        self.assertEqual(self.run_once(), ["The password vault needs an update"])

    def test_a_test_says_so(self):
        self.vault.up = False
        self.assertEqual(self.run_once("--after", "0", "--prefix", "TEST: "), ["TEST: The password vault is down"])


if __name__ == "__main__":
    SCRIPT = sys.argv.pop(1)
    unittest.main()
