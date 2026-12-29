"""The rules of pool-backup.py that need no disk. Whole runs: pool-backup-vm.nix."""

import importlib.util
import json
import os
import re
import sys
import tempfile
import unittest

HOUR, DAY = 3600, 86400
CONFIG = {
    "pool": {"mountPoint": "/pool", "uuid": "x"}, "host": "h", "sources": ["folder", "notes/a", "one.txt"],
    "maxShrinkPercent": 20, "restoreBytes": 100, "restoreFiles": 5,
}


def load(folder):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as settings:
        json.dump(CONFIG, settings)
    os.environ["POOL_BACKUP_CONFIG"] = settings.name
    sys.dont_write_bytecode = True
    sys.path.insert(0, folder)
    spec = importlib.util.spec_from_file_location("pool_backup", f"{folder}/pool-backup.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Sample(unittest.TestCase):
    def test_nothing_to_choose_from_chooses_nothing(self):
        self.assertEqual(backup.sample([]), ([], 0))
        self.assertEqual(backup.sample([(False, 101, "folder/large"), (False, 1, "folder/what?")]), ([], 0))

    def test_a_hard_link_is_never_chosen_as_its_size_is_not_known(self):
        found = [(False, 101, "folder/large"), (True, 0, "folder/link"), (False, 3, "folder/small")]
        self.assertEqual(backup.sample(found), (["folder/small"], 3))

    def test_the_bytes_have_a_limit_and_every_source_has_a_turn(self):
        found = [(False, 40, f"folder/{n}") for n in range(50)] + [(False, 10, "one.txt")]
        for _ in range(50):
            picked, total = backup.sample(found)
            self.assertLessEqual(total, 100)
            self.assertIn("one.txt", picked)
            self.assertEqual(total, 40 * (len(picked) - 1) + 10)


class Doubts(unittest.TestCase):
    def test_clock(self):
        before = {"time": 1000 * DAY, "up": 5 * DAY, "boot": "a"}
        later = lambda time, up, boot="a": backup.clock_doubt(before, {"time": before["time"] + time, "up": before["up"] + up, "boot": boot})
        self.assertIsNone(later(DAY, DAY))
        self.assertIsNone(later(3 * DAY, 60, "b"))
        self.assertIn("went back", later(-HOUR, DAY))
        self.assertIn("went back", later(-HOUR, 60, "b"))
        self.assertIn("jumped 24.0 h", later(2 * DAY, DAY))
        self.assertIn("days since", later(400 * DAY, 60, "b"))

    def test_shrunk(self):
        before = {"folder": [100, 1000], "one.txt": [1, 10], "left-the-list": [5, 5]}
        self.assertEqual(backup.shrunk(before, {"folder": [80, 800], "one.txt": [1, 10]}), [])
        self.assertEqual(len(backup.shrunk(before, {"folder": [79, 1000], "one.txt": [1, 10]})), 1)
        self.assertEqual(len(backup.shrunk(before, {"folder": [100, 799], "one.txt": [1, 10]})), 1)
        self.assertEqual(len(backup.shrunk(before, {"folder": [100, 1000]})), 1)


class Missed(unittest.TestCase):
    def test_only_a_file_that_was_there_all_the_time(self):
        with tempfile.TemporaryDirectory() as pool:
            backup.POOL["mountPoint"] = pool
            open(f"{pool}/a", "w").close()
            made = os.lstat(f"{pool}/a").st_ctime
            self.assertTrue(backup.missed("a", made + 1))
            self.assertFalse(backup.missed("a", made - 1), "made anew during the pass")
            self.assertFalse(backup.missed("b", made + 1), "gone")
            self.assertTrue(backup.missed("odd?", made + 1))


class Names(unittest.TestCase):
    def test_the_path_in_each_kind_of_warning(self):
        for kind, text, path in (
            ("FileChangedWarning", "a: b/c: file changed while we backed it up", "a: b/c"),
            ("BackupFileNotFoundError", "a: b/c: open: [Errno 2] No such file or directory: 'c'", "a: b/c"),
            ("BackupFileNotFoundError", "a/c: [Errno 2] No such file or directory: 'c'", "a/c"),
            ("BackupRaceConditionError", "a/c: file type or inode changed while we backed it up (race condition, skipped file)", "a/c"),
        ):
            self.assertEqual(backup.warned(kind, text), path)

    def test_a_source_owns_whole_names_only(self):
        self.assertEqual(backup.source_of("folder/a"), "folder")
        self.assertEqual(backup.source_of("folder-old/a"), "")
        self.assertEqual(backup.source_of("notes/a/b"), "notes/a")

    def test_a_pattern_means_exactly_its_path(self):
        self.assertEqual(backup.pattern("a/b c"), "+ pf:a/b c")
        for path in (" lead", "new\nline", "end ", "a.b\t"):
            regex = backup.pattern(path).removeprefix("+ re:")
            self.assertTrue(re.search(regex, path))
            self.assertFalse(re.search(regex, path + "x"))
        self.assertTrue(re.search(backup.pattern("odd?").removeprefix("+ re:"), "odd\udce9"))


if __name__ == "__main__":
    backup = load(sys.argv[1])
    unittest.main(argv=sys.argv[:1], verbosity=2)
