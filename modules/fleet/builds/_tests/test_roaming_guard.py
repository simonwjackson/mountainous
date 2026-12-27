"""Usage: python3 test_roaming_guard.py GUARD"""

import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest

spec = importlib.util.spec_from_file_location("guard", sys.argv.pop(1))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def said(amount, version=1):
    return json.dumps({"version": version, "amount": amount, "words": "…"})


class Ask(unittest.TestCase):
    def test_it_beats_while_it_waits_and_waits_no_longer_than_it_may(self):
        beats, limit = [], guard.LIMIT
        notify, guard.notify, guard.LIMIT = guard.notify, beats.append, 2
        try:
            self.assertEqual(guard.ask(["sh", "-c", "echo '%s'" % said("everything")]), "go")
            began = time.monotonic()
            self.assertIsNone(guard.ask(["sh", "-c", "sleep 30 & sleep 30"]))
            self.assertLess(time.monotonic() - began, 5)
            self.assertGreaterEqual(len(beats), 2)
            self.assertIsNone(guard.ask(["/no/such/program"]))
        finally:
            guard.notify, guard.LIMIT = notify, limit


class Guard(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)
        self.now = 0
        self.guard = guard.Guard(self.root, [], clock=lambda: self.now)
        self.asked = 0

    def answer(self, value):
        def ask(_):
            self.asked += 1
            return value

        guard.ask = ask

    def build(self, name, pids="7\n"):
        build = self.root / f"nix-build-uid-{name}"
        build.mkdir()
        (build / "cgroup.procs").write_text(pids)
        (build / "cgroup.freeze").write_text("0\n")
        (build / "cgroup.kill").write_text("")
        return build

    def test_only_the_whole_answer_counts(self):
        for code, text, want in (
            (0, said("everything"), "go"), (1, said("nothing"), "still"), (2, said("unknown"), "leave"),
            (0, said("nothing"), None), (1, said("everything"), None), (0, said("everything", 2), None),
            (0, "", None), (0, "{}", None), (0, "[]", None), (70, said("everything"), None), (64, "no", None),
        ):
            self.assertEqual(guard.understand(code, text), want, (code, text))

    def test_without_a_build_nobody_is_asked(self):
        self.answer("still")
        self.build(1, pids="")
        self.guard.look()
        self.assertEqual(self.asked, 0)

    def test_still_and_on(self):
        one, two = self.build(1), self.build(2)
        frozen = lambda: [(b / "cgroup.freeze").read_text().strip() for b in (one, two)]
        self.answer("still")
        self.assertIn("2 builds stand still", self.guard.look())
        self.assertEqual(frozen(), ["1", "1"])
        self.answer("leave")
        self.assertIsNone(self.guard.look())
        self.assertEqual(frozen(), ["1", "1"], "I do not know thaws nothing")
        self.answer("go")
        self.guard.look()
        self.assertEqual(frozen(), ["0", "0"])
        self.answer("leave")
        self.guard.look()
        self.assertEqual(frozen(), ["0", "0"], "and freezes nothing")

    def test_no_answer_for_long_ends_them_and_too_hot_never_does(self):
        one = self.build(1)
        self.answer("still")
        for self.now in range(0, 7200, 60):
            self.guard.look()
        self.assertEqual((one / "cgroup.kill").read_text(), "")
        self.answer(None)
        start = self.now
        while not (one / "cgroup.kill").read_text():
            self.assertEqual((one / "cgroup.freeze").read_text().strip(), "1")
            self.now += 5
            self.guard.look()
        self.assertEqual(self.now - start, guard.GIVE_UP + 5)

    def test_an_answer_in_between_begins_the_wait_anew(self):
        one = self.build(1)
        for value in (None, "still", None, "leave", None):
            self.answer(value)
            self.now += guard.GIVE_UP - 1
            self.guard.look()
        self.assertEqual((one / "cgroup.kill").read_text(), "")


if __name__ == "__main__":
    unittest.main(verbosity=1)
