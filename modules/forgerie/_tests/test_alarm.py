"""alarm.py as its timer runs it, against made-up servers on this machine and a notify that only writes down. test_alarm.py ALARM.PY"""

import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest

ALARM = sys.argv.pop(1)


class Port:
    """A made-up machine's port. what: None (nothing listens), "answers", "silent", "odd" or "closes"."""

    def __init__(self):
        self.hole = socket.socket()
        self.hole.bind(("127.0.0.1", 0))
        self.number = self.hole.getsockname()[1]
        self.asked = []
        self.listener = None
        self.held = []

    def set(self, what):
        if self.listener:
            self.listener.shutdown(socket.SHUT_RDWR)
            self.listener.close()
            self.listener = None
        self.hole.close()
        while self.held:
            self.held.pop().close()
        if what:
            self.listener = socket.create_server(("127.0.0.1", self.number))
            threading.Thread(target=self.serve, args=(self.listener, what), daemon=True).start()
        return self

    def serve(self, listener, what):
        while True:
            try:
                line, _ = listener.accept()
            except OSError:
                return
            if what == "silent":
                self.held.append(line)
                continue
            if what != "closes":
                self.asked.append(line.recv(100))
                line.sendall(b'{"type":"error","message":"Wrong token"}\n' if what == "answers" else b"SSH-2.0-x\r\n")
            line.close()


class Alarm(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.dir = Path(self.folder.name)
        self.told, self.broken = self.dir / "told", self.dir / "broken"
        self.notify = self.dir / "notify"
        self.notify.write_text(f'#!/bin/sh\n[ ! -e {self.broken} ] || exit 1\nshift 4; echo "$1 / $3" >>{self.told}\n')
        self.notify.chmod(0o755)
        self.server, self.ssh, self.witness = Port().set("answers"), Port().set("odd"), Port().set("odd")
        self.now, self.found = 1_800_000_000, []
        self.addresses = {"server": f"127.0.0.1:{self.server.number}", "machine": f"127.0.0.1:{self.ssh.number}", "witness": f"127.0.0.1:{self.witness.number}"}

    def tearDown(self):
        for port in (self.server, self.ssh, self.witness):
            port.set(None)
        self.folder.cleanup()

    def run_for(self, minutes):
        """The codes of a look each minute."""
        codes = []
        for _ in range(minutes):
            self.now += 60
            p = subprocess.run(
                [sys.executable, ALARM, *(w for k, a in self.addresses.items() for w in (f"--{k}", a)), "--state", self.dir / "state",
                 "--notify", self.notify, "--name", "aka", "--now", str(self.now), "--connect", "0.3", "--patience", "0.3", "--pause", "0"],
                capture_output=True, text=True, timeout=20)  # fmt: skip
            self.assertNotIn("Traceback", p.stderr)
            self.found.append(p.stdout.split(",")[0].strip())
            codes.append(p.returncode)
        return codes

    def messages(self):
        return self.told.read_text().splitlines() if self.told.exists() else []

    # 192.0.2.x is for documents: no machine has it, and nothing answers.
    def far(self, *names):
        for name in names:
            self.addresses[name] = "192.0.2.1:9"

    def test_well(self):
        self.assertEqual(self.run_for(3), [0, 0, 0])
        self.assertEqual((self.found, self.messages()), (["up"] * 3, []))
        self.assertEqual(self.server.asked[0], b'{"type":"ping"}\n')

    def test_off_is_told_once_and_back_once(self):
        self.run_for(2)
        self.server.set(None)
        self.run_for(5)
        self.assertEqual(self.messages(), [])
        self.assertEqual(set(self.run_for(30)), {0})
        self.assertEqual(len(self.messages()), 1)
        self.assertIn("Forgerie does not answer / It is off; fuji itself is there, for 5 minutes", self.messages()[0])
        self.server.set("answers")
        self.run_for(1)
        self.assertEqual(len(self.messages()), 1)
        self.run_for(10)
        self.assertEqual(len(self.messages()), 2)
        self.assertIn("Forgerie is back / It answers again, after about 36 minutes", self.messages()[1])

    def test_one_good_look_ends_nothing(self):
        self.server.set(None)
        self.run_for(4)
        self.server.set("answers")
        self.run_for(1)
        self.server.set(None)
        self.run_for(3)
        self.assertEqual(len(self.messages()), 1)

    def test_a_long_update(self):
        """The slowest good start seen, 384 s, after a stop and a switch of a minute: off, then silent, then there."""
        self.server.set(None)
        self.run_for(1)
        self.server.set("silent")
        self.run_for(7)
        self.server.set("answers")
        self.run_for(5)
        self.assertEqual((self.messages(), self.found[1]), ([], "silent"))

    def test_the_longest_start_an_update_waits_for(self):
        self.server.set(None)
        self.run_for(1)
        self.server.set("silent")
        self.run_for(10)
        self.server.set("answers")
        self.run_for(3)
        self.assertEqual(self.messages(), [])

    def test_a_hang_is_told(self):
        for how in "silent", "odd", "closes":
            with self.subTest(how):
                self.told.unlink(missing_ok=True)
                (self.dir / "state").unlink(missing_ok=True)
                self.server.set(how)
                self.run_for(12)
                self.assertEqual(self.messages(), [])
                self.run_for(8)
                self.assertEqual(len(self.messages()), 1)
                self.assertIn("gives no answer, for 12 minutes", self.messages()[0])

    def test_fuji_is_gone(self):
        self.far("server", "machine")
        self.run_for(10)
        self.assertEqual((set(self.found), len(self.messages())), ({"gone"}, 1))
        self.assertIn("fuji cannot be reached / aka has had no answer from the machine for 5 minutes", self.messages()[0])

    def test_it_cannot_ask(self):
        self.far("server", "machine", "witness")
        self.assertEqual(self.run_for(8), [0] * 4 + [1] * 4)
        self.assertEqual((set(self.found), self.messages()), ({"blind"}, []))

    def test_time_that_nobody_watched_does_not_count(self):
        self.server.set(None)
        self.run_for(3)
        self.now += 7200  # aka was off
        self.run_for(1)
        self.assertEqual(self.messages(), [])
        self.run_for(3)
        self.assertEqual(len(self.messages()), 1)

    def test_a_message_that_did_not_go_out_is_tried_again(self):
        self.server.set(None)
        self.broken.touch()
        self.assertEqual(self.run_for(8)[-2:], [1, 1])
        self.broken.unlink()
        self.assertEqual(self.run_for(3), [0, 0, 0])
        self.assertEqual(len(self.messages()), 1)
        self.server.set("answers")
        self.broken.touch()
        self.assertEqual(self.run_for(3), [0, 1, 1])
        self.broken.unlink()
        self.run_for(3)
        self.assertEqual(len(self.messages()), 2)

    def test_a_broken_state_starts_anew(self):
        (self.dir / "state").write_text("{")
        self.assertEqual(self.run_for(1), [0])
        self.assertEqual(json.loads((self.dir / "state").read_text())["good"], 1)


if __name__ == "__main__":
    unittest.main()
