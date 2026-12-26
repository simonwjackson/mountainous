"""The parts of nix-build-there.py that need no machine. Usage: python3 test_nix_build_there.py SCRIPT"""

import importlib.util
import sys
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

    def test_unknown_numbers(self):
        self.assertEqual(there.order({"a": machine(None), "b": machine(60)}, {})[0], "b")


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
