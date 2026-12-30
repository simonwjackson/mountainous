"""modules/fleet/network/certificate-watch.py against real TLS servers with
certificates of its own making, and a notify program that records.

Run: python3 test_certificate_watch.py path/to/certificate-watch.py
"""

import datetime
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest

SCRIPT = None


class Watch(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.sent = self.root / "sent"
        self.sent.touch()
        self.notify = self.root / "notify"
        self.notify.write_text(
            f'#!{shutil.which("bash")}\n[ -e {self.root}/broken ] && exit 1\nprintf "%s|%s\\n" "$5" "$7" >>{self.sent}\n'
        )
        self.notify.chmod(0o755)

    def tearDown(self):
        shutil.rmtree(self.root)

    def serve(self, began: int, ends: int) -> int:
        """A server whose certificate began and ends so many days from now."""
        now = datetime.datetime.now(datetime.timezone.utc)
        stamp = lambda days: (now + datetime.timedelta(days=days)).strftime("%Y%m%d%H%M%SZ")
        subprocess.run(
            ["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
             "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
             "-not_before", stamp(began), "-not_after", stamp(ends),
             "-keyout", self.root / "key", "-out", self.root / "crt"],
            check=True, capture_output=True,
        )  # fmt: skip
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(self.root / "crt", self.root / "key")
        listener = socket.create_server(("localhost", 0))
        self.addCleanup(listener.close)

        def answer():
            while True:
                try:
                    plain, _ = listener.accept()
                except OSError:
                    return
                try:
                    with context.wrap_socket(plain, server_side=True) as secure:
                        secure.recv(1)
                except OSError:
                    pass

        threading.Thread(target=answer, daemon=True).start()
        return listener.getsockname()[1]

    def run_once(self, port: int) -> tuple[int, str]:
        result = subprocess.run(
            [sys.executable, SCRIPT, "--host", "rakku", "--notify", self.notify, "--port", str(port),
             "--authority", self.root / "crt", "tsnet-proxy-vela=localhost"],
            capture_output=True, text=True,
        )  # fmt: skip
        return result.returncode, self.sent.read_text()

    def test_silent_while_a_renewal_has_time(self):
        self.assertEqual(self.run_once(self.serve(-66, 24)), (0, ""))

    def test_told_some_days_before_the_end(self):
        status, sent = self.run_once(self.serve(-76, 14))
        self.assertEqual(status, 0)
        self.assertRegex(sent, r"^The certificate of localhost ends on [A-Z][a-z]{2} \d+\|")
        self.assertIn("On rakku: journalctl -u tsnet-proxy-vela", sent)

    def test_a_shorter_certificate_is_told_later(self):
        self.assertEqual(self.run_once(self.serve(-35, 10)), (0, ""))
        self.assertIn("ends on", self.run_once(self.serve(-38, 7))[1])

    def test_told_when_it_has_ended(self):
        self.assertIn("is not valid|Apps refuse it: certificate has expired", self.run_once(self.serve(-90, -1))[1])

    def test_no_answer_is_not_told(self):
        self.serve(-1, 89)
        with socket.create_server(("localhost", 0)) as unused:
            port = unused.getsockname()[1]
        self.assertEqual(self.run_once(port), (0, ""))

    def test_a_message_that_fails_fails_the_run(self):
        (self.root / "broken").touch()
        self.assertEqual(self.run_once(self.serve(-76, 14))[0], 1)


if __name__ == "__main__":
    SCRIPT = sys.argv.pop(1)
    unittest.main()
