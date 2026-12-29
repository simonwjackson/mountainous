"""watch.py against a made-up server, a made-up fuji (a file with what its unit says) and a `pi` that only writes down what it is asked.
test_watch.py WATCH.PY"""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

WATCH = sys.argv[1]
from test_alarm import Port  # noqa: E402 (it takes the argument)

FROM = "3:55:41 PM from /nix/store/a-old to /nix/store/b-new\n3:55:41 PM the server stops\n"


class Watch(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.dir = Path(self.folder.name)
        self.unit, self.asked = self.dir / "unit", self.dir / "asked"
        self.says("inactive\n")
        (self.dir / "ssh").write_text(f"cat {self.unit}\n")
        (self.dir / "pi").write_text(f'echo "$*" >>{self.asked}; echo repaired\n')
        (self.dir / "forgerie-watch").mkdir()
        (self.dir / "forgerie-watch/task.md").write_text("THE TASK")
        self.ports = {"server": Port().set("answers"), "machine": Port().set("odd"), "witness": Port().set("odd")}

    def tearDown(self):
        self.p.kill()
        self.p.communicate()
        for port in self.ports.values():
            port.set(None)
        self.folder.cleanup()

    def says(self, text):
        new = self.unit.with_suffix(".new")
        new.write_text(text)
        new.replace(self.unit)

    def begin(self, *more):
        """With limits of seconds: 3 off, 6 silent."""
        where = [w for k, port in self.ports.items() for w in (f"--{k}", f"127.0.0.1:{port.number}")]
        self.p = subprocess.Popen(
            [sys.executable, "-B", WATCH, "watch", *where, "--ssh", f"sh {self.dir}/ssh", "--pi", f"sh {self.dir}/pi", "--every", "0.2",
             "--after", "0.05", "--slow", "0.1", "--quick", *more],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env={**os.environ, "XDG_STATE_HOME": str(self.dir)})  # fmt: skip
        time.sleep(1)

    def end(self):
        out = self.p.communicate(timeout=40)[0]
        self.assertNotIn("Traceback", out)
        return self.p.returncode, out

    def calls(self):
        return self.asked.read_text() if self.asked.exists() else ""

    def test_a_good_update(self):
        self.begin()
        self.says("active\n" + FROM)
        self.ports["server"].set(None)
        time.sleep(1.5)
        self.ports["server"].set("answers")
        self.says("active\npam_unix(runuser:session): session closed\n" + FROM)
        time.sleep(1)
        self.assertIsNone(self.p.poll())
        self.says("inactive\n" + FROM + "3:58:05 PM GOOD: the new version runs\n3:58:06 PM the claim `server` was not given back\n")
        code, out = self.end()
        self.assertEqual((code, self.calls()), (0, ""))
        self.assertIn("fuji: 3:58:05 PM GOOD: the new version runs", out)

    def test_not_good_is_no_end_and_back_is_one(self):
        self.begin()
        self.says("inactive\n" + FROM + "3:57:00 PM NOT GOOD: it died twice - the version before comes back\n")
        time.sleep(1)
        self.assertIsNone(self.p.poll())
        self.says("inactive\n" + FROM + "3:59:00 PM BACK: the version before runs\n")
        self.assertEqual((self.end()[0], self.calls()), (0, ""))

    def test_an_alarm_calls_pi_once_with_the_task(self):
        self.begin()
        self.says("failed\n" + FROM + "3:59:00 PM ALARM: the version before is not good either\n3:59:01 PM the claim `server` was not given back\n")
        code, out = self.end()
        self.assertEqual(code, 1)
        self.assertIn("repaired", out)
        self.assertEqual(self.calls().count("THE TASK"), 1)
        self.assertIn("the update says ALARM", self.calls())
        self.assertIn("3:59:00 PM ALARM: the version before is not good either", self.calls())

    def test_a_server_that_stays_off_calls_pi(self):
        self.begin()
        self.says("active\n" + FROM)
        self.ports["server"].set(None)
        time.sleep(5)  # past the limit, but the update may still put the version before back
        self.assertEqual((self.p.poll(), self.calls()), (None, ""))
        self.says("failed\n" + FROM)
        code, out = self.end()
        self.assertEqual((code, out.count("pi waits")), (1, 1))
        self.assertIn("Forgerie does not answer for 1 minutes (off)", self.calls())
        self.assertNotIn("STILL RUNS", self.calls())

        self.asked.unlink()
        self.says("active\n" + FROM)
        self.ports["server"].set("answers")
        self.begin("--hold", "0.1")
        self.ports["server"].set(None)
        self.assertEqual(self.end()[0], 1)
        self.assertIn("The unit STILL RUNS: only look and write what you see, change nothing", self.calls())

    def test_a_slow_start_calls_nobody(self):
        self.begin()
        self.says("active\n" + FROM)
        self.ports["server"].set("silent")
        time.sleep(4.5)
        self.ports["server"].set("answers")
        self.says("inactive\n" + FROM + "3:59:00 PM GOOD: the new version runs\n")
        self.assertEqual((self.end()[0], self.calls()), (0, ""))

    def test_a_restart_of_fuji_and_the_rest_after_it(self):
        self.begin()
        self.says("active\n" + FROM)
        self.ports["server"].set(None)
        self.says("")
        time.sleep(1)
        self.ports["server"].set("answers")
        self.says("active\n" + FROM + "4:01:00 PM an update was cut, from /nix/store/a-old to /nix/store/b-new\n")
        time.sleep(1)
        self.assertIsNone(self.p.poll())
        self.says("inactive\n" + FROM + "4:01:00 PM an update was cut, from /nix/store/a-old to /nix/store/b-new\n4:03:00 PM GOOD: it runs\n")
        self.assertEqual((self.end()[0], self.calls()), (0, ""))

    def test_an_update_that_never_begins(self):
        self.begin("--wait", "0.05")
        code, out = self.end()
        self.assertEqual((code, self.calls()), (2, ""))
        self.assertIn("did not begin", out)

    def test_pi_cannot_be_started(self):
        self.begin("--pi", "/nowhere/pi")
        self.says("failed\n" + FROM + "3:59:00 PM ALARM: it ended early\n")
        code, out = self.end()
        self.assertEqual(code, 1)
        self.assertIn("PI DID NOT DO IT", out)


if __name__ == "__main__":
    unittest.main()
