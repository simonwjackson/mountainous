"""The parts of nix-build-there.py that need no machine. Usage: python3 test_nix_build_there.py SCRIPT"""

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("there", sys.argv.pop(1))
there = importlib.util.module_from_spec(spec)
spec.loader.exec_module(there)


def machine(used, waiting=0, speed=None, threads=4):
    return {
        "cpu": {"used_pct": used, "threads": threads},
        "speed": speed and {"all": speed},
        "runs": [{"state": "waiting"}] * waiting + [{"state": "running"}],
    }


class Choice(unittest.TestCase):
    def test_this_afternoon(self):
        # Aka had four runs in its line while Myoko stood at 7 % (2026-12-26, 1:39 PM).
        now = {"aka": machine(99, 4, 6457, 12), "myoko": machine(7, 0, 5932, 16)}
        self.assertEqual(there.order(now, {"aka": 1.0, "myoko": 0.0}), ["myoko", "aka"])

    def test_inputs_decide_between_two_with_room(self):
        two = {"aka": machine(5, 0, 6457), "myoko": machine(7, 0, 5932)}
        self.assertEqual(there.order(two, {"aka": 0.2, "myoko": 0.9})[0], "myoko")
        self.assertEqual(there.order(two, {"aka": 0.91, "myoko": 0.89})[0], "aka", "almost the same: the faster one")

    def test_all_busy_the_shortest_line(self):
        busy = {"aka": machine(99, 4, 6457), "myoko": machine(97, 1, 5932)}
        self.assertEqual(there.order(busy, {})[0], "myoko")

    def test_a_busy_native_one_before_an_idle_one_that_emulates(self):
        arm = {"aka": machine(5, 0, 6457, 12), "tablet": machine(80, 1, 3000, 8)}
        self.assertEqual(there.order(arm, {"aka": 1.0, "tablet": 0.0}, ["aka"]), ["tablet", "aka"])
        self.assertEqual(there.order(arm, {"aka": 1.0, "tablet": 0.0})[0], "aka", "x86 work goes by room as before")

    def test_unknown_numbers(self):
        self.assertEqual(there.order({"a": machine(None), "b": machine(60)}, {})[0], "b")


class Slots(unittest.TestCase):
    AKA = {"name": "aka", "maxJobs": 3, "emulates": {"aarch64-linux": 2}}

    def test_an_emulated_system_has_its_own(self):
        self.assertEqual(there.slots("aka", self.AKA, {"x86_64-linux"}), ("aka", 3))
        self.assertEqual(there.slots("aka", self.AKA, {"aarch64-linux", "x86_64-linux"}), ("aka-aarch64-linux", 2))
        self.assertEqual(there.slots("myoko", {"maxJobs": 2}, {"x86_64-linux"}), ("myoko", 2))

    def test_never_more_arm_builds_than_two(self):
        with tempfile.TemporaryDirectory() as folder:
            os.environ["XDG_RUNTIME_DIR"] = folder
            front = there.There({"nix": "nix", "launcher": "launcher", "builders": [self.AKA]})
            front.systems = {"aarch64-linux"}
            held = [front.take("aka") for _ in range(4)]
            self.assertEqual([len(h) for h in held], [1, 1, 0, 0])
            front.systems = {"x86_64-linux"}
            x86 = [front.take("aka") for _ in range(3)]
            self.assertEqual([len(h) for h in x86], [2, 1, 0], "ARM builds take none of the others' slots")
            for file in sum(held + x86, []):
                file.close()


class PassedOn(unittest.TestCase):
    def run_(self, words, code=1):
        child = subprocess.Popen(["printf", "%s", words], stdout=subprocess.PIPE)
        words = child.communicate()[0].decode()
        child = subprocess.Popen(["sh", "-c", 'printf "%s" "$1" >&2; exit "$2"', "sh", words, str(code)], stderr=subprocess.PIPE)
        return there.passed_on(child)

    def test_what_is_the_same_everywhere(self):
        for words in (
            "error: hash mismatch in fixed-output derivation '/nix/store/a.drv':\n  specified: x",
            "error: Cannot build '/nix/store/a.drv'.\n       Reason: x\n\x1b[31;1merror:\x1b[0m output '/nix/store/a' is not allowed to refer to the following paths:",
            "error: a killed after writing more than 100 bytes of log output",
        ):
            self.assertEqual(self.run_(words), (1, True), words)

    def test_what_may_be_the_device(self):
        for words in (
            "error: Cannot build '/nix/store/a.drv'.\n       Reason: builder failed with exit code 101.",
            "       Reason: builder failed due to signal 9 (Killed).",
            "error: Nix daemon disconnected unexpectedly (maybe it crashed?)",
            "error: a timed out after 60 seconds",
            "error: writing to file: No space left on device",
            "error: builder for '/nix/store/a.drv' failed to produce output path for output 'out' at /b",
        ):
            self.assertEqual(self.run_(words), (1, False), words)

    def test_the_words_of_a_build_are_not_nix(self):
        for line in ("a> error: hash mismatch in fixed-output derivation", "       > error: hash mismatch in fixed-output derivation", "error: 3 > 2 hash mismatch in fixed-output"):
            self.assertEqual(self.run_(line + "\nerror: Cannot build"), (1, False), line)
        self.assertEqual(self.run_("", 0), (0, False))


class NoLauncher(unittest.TestCase):
    def test_native_ones_first_and_nobody_who_roams(self):
        front = there.There({"nix": "nix", "launcher": "/no/launcher", "builders": [
            {"name": "aka", "systems": ["x86_64-linux", "aarch64-linux"], "emulates": {"aarch64-linux": 2}, "features": []},
            {"name": "pocket", "systems": ["aarch64-linux"], "features": [], "roams": True},
            {"name": "server", "systems": ["aarch64-linux", "x86_64-linux"], "features": []},
        ]})

        class Plan:
            stdout = ""

        def read(*args, **_):
            if args[0] == "/no/launcher":
                raise OSError
            return Plan

        front.read = read
        real, there.needs = there.needs, lambda paths: (systems, set())
        try:
            systems = {"aarch64-linux"}
            self.assertEqual(front.choose([], {}, str), ["server", "aka"])
            systems = {"x86_64-linux"}
            self.assertEqual(front.choose([], {}, str), ["aka", "server"])
        finally:
            there.needs = real


class Words(unittest.TestCase):
    def test_what_the_agents_write(self):
        split = there.split
        self.assertEqual(split([".#x", "--no-link", "--print-out-paths", "-L"]), ([".#x"], ["-L"], True))
        self.assertEqual(split(["-L", "--keep-going", "--no-link", "/nix/store/a.drv^*"]), (["/nix/store/a.drv^*"], ["-L", "--keep-going"], False))
        self.assertEqual(split(["--impure", "--expr", "import ./x {}", "--no-link"]), (["--impure", "--expr", "import ./x {}"], [], False))
        self.assertEqual(split(["-f", "vm.nix", "--argstr", "a", "b"]), (["-f", "vm.nix", "--argstr", "a", "b"], [], True))
        self.assertEqual(split([]), ([], [], True))

    def test_what_it_leaves_to_nix(self):
        for words in (["--store", "x"], ["--rebuild"], ["--max-jobs", "0"], ["-o"], ["--dry-run"], ["--option", "a", "b"]):
            self.assertIsNone(there.split(words), words)


if __name__ == "__main__":
    unittest.main(verbosity=1)
