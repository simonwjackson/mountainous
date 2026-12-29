"""The rules of pool-backup.py that need no disk. Whole runs: pool-backup-vm.nix."""

import importlib.util
import json
import os
import re
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path

HOUR, DAY = 3600, 86400
CONFIG = {
    "pool": {"mountPoint": "/pool", "uuid": "x"}, "host": "h", "sources": ["folder", "notes/a", "one.txt"],
    "exclude": ["folder/out"], "maxShrinkPercent": 20, "restoreBytes": 100, "restoreFiles": 5, "compression": "none",
}


def load(folder, name="pool-backup"):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as settings:
        json.dump(CONFIG, settings)
    os.environ["POOL_BACKUP_CONFIG"] = settings.name
    sys.dont_write_bytecode = True
    sys.path.insert(0, folder)
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), f"{folder}/{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Sample(unittest.TestCase):
    def test_nothing_to_choose_from_chooses_nothing(self):
        self.assertEqual(backup.sample([]), ([], 0))
        self.assertEqual(backup.sample([("-", 101, "folder/large")]), ([], 0))

    def test_a_hard_link_is_never_chosen_as_its_size_is_not_known(self):
        found = [("-", 101, "folder/large"), ("h", 0, "folder/link"), ("-", 3, "folder/small")]
        self.assertEqual(backup.sample(found), (["folder/small"], 3))

    def test_the_bytes_have_a_limit_and_every_source_has_a_turn(self):
        found = [("-", 40, f"folder/{n}") for n in range(50)] + [("-", 10, "one.txt")]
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
        self.assertEqual(backup.shrunk(before, {"folder": [80, 800], "one.txt": [1, 10]}), {})
        self.assertEqual(len(backup.shrunk(before, {"folder": [79, 1000], "one.txt": [1, 10]})), 1)
        self.assertEqual(len(backup.shrunk(before, {"folder": [100, 799], "one.txt": [1, 10]})), 1)
        self.assertEqual(len(backup.shrunk(before, {"folder": [100, 1000]})), 1)


    def test_many_small_losses_count_as_one_large_one(self):
        history = [{"archive": str(n), "time": n * DAY, "sources": {"folder": [100 - 10 * n, 1000]}} for n in range(3)]
        self.assertEqual(backup.baseline(history, 3 * DAY), {"folder": (100, 1000)})
        self.assertIn("folder", backup.shrunk(backup.baseline(history, 3 * DAY), {"folder": [72, 1000]}))
        self.assertFalse(backup.shrunk(backup.baseline(history[-1:], 3 * DAY), {"folder": [72, 1000]}), "against the last one alone it passes")

    def test_with_nothing_from_30_days_the_newest_one_counts(self):
        history = [{"archive": "a", "time": 0, "sources": {"folder": [9, 9]}}, {"archive": "b", "time": DAY, "sources": {"folder": [5, 5]}}]
        self.assertEqual(backup.baseline(history, 99 * DAY), {"folder": (5, 5)})

    def test_an_approval_is_for_that_loss_and_no_larger_one(self):
        approval = {"sources": {"folder": [50, 500]}}
        self.assertTrue(backup.allowed(approval, "folder", {"folder": [50, 500]}))
        self.assertFalse(backup.allowed(approval, "folder", {"folder": [49, 500]}))
        self.assertFalse(backup.allowed(approval, "one.txt", {"one.txt": [1, 1]}))
        self.assertFalse(backup.allowed(None, "folder", {"folder": [50, 500]}))

    def test_an_approval_is_used_once_and_not_after_two_days_or_a_restart(self):
        with tempfile.TemporaryDirectory() as folder:
            backup.STATE = Path(folder)
            now = backup.clock()
            for at, counts in (
                (now, True), (now | {"up": now["up"] - 3 * DAY}, False), (now | {"boot": "other"}, False),
            ):
                backup.put("d", "approved-coverage", json.dumps({"sources": {}, "at": at}))
                self.assertEqual(backup.take_approval("d", "coverage") is not None, counts)
                self.assertIsNone(backup.take_approval("d", "coverage"))


class Prove(unittest.TestCase):
    """A backup against the pool: each way in which something can be missing."""

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.pool = Path(self.folder.name)
        backup.POOL["mountPoint"] = str(self.pool)
        (self.pool / "folder/sub").mkdir(parents=True)
        (self.pool / "folder/out").mkdir()
        (self.pool / "folder/out/x").write_text("x")
        for name in ("a", "b", "odd \udce9"):
            (self.pool / "folder" / name).write_text("four")
        os.symlink("a", self.pool / "folder/link")
        self.before = backup.inventory(["folder"])
        self.listing = [("d", 0, "folder"), ("d", 0, "folder/sub"), ("-", 4, "folder/a"), ("-", 4, "folder/b"),
                        ("-", 4, "folder/odd \udce9"), ("l", 0, "folder/link")]

    def wrong(self, *without, listing=None, started=None):
        kept = [e for e in listing or self.listing if e[2] not in without]
        return backup.prove(kept, ["folder"], self.before, started or time.time() + 9)[1]

    def test_whole(self):
        coverage, wrong, _ = backup.prove(self.listing, ["folder"], self.before, time.time() + 9)
        self.assertEqual((coverage, wrong), ({"folder": [3, 12]}, []))

    def test_each_kind_that_is_left_out_without_a_word(self):
        for path in ("folder/a", "folder/sub", "folder/link", "folder/odd \udce9"):
            self.assertEqual(len(self.wrong(path)), 1, path)

    def test_two_names_that_print_alike_are_two_files(self):
        (self.pool / "folder/odd \udce8").write_text("four")
        self.before = backup.inventory(["folder"])
        self.assertEqual(len(self.wrong()), 1)

    def test_a_file_that_was_read_in_part(self):
        short = [("-", 3, p) if p == "folder/a" else (m, s, p) for m, s, p in self.listing]
        self.assertIn("another size", self.wrong(listing=short)[0])

    def test_a_file_that_was_replaced_under_borg_is_missing(self):
        (self.pool / "new").write_text("four")
        (self.pool / "new").replace(self.pool / "folder/a")
        self.assertIn("folder/a: not in the backup", self.wrong("folder/a", started=1))

    def test_a_file_that_moved_past_borg_is_missing(self):
        (self.pool / "folder/a").rename(self.pool / "folder/sub/a")
        self.assertIn("folder/sub/a: not in the backup", self.wrong(started=1))

    def test_what_is_new_or_gone_is_no_loss(self):
        keep = open(self.pool / "folder/b")  # its inode is not given to the new file
        self.addCleanup(keep.close)
        (self.pool / "folder/new").write_text("x")
        (self.pool / "folder/b").unlink()
        self.assertEqual(self.wrong("folder/b", started=1), [])


class Create(unittest.TestCase):
    def test_what_borg_says_or_does_not_say(self):
        warn = lambda kind, text: (kind, text, "WARNING")
        gone = warn("BackupFileNotFoundError", "folder/zz: open: [Errno 2] No such file")
        for code, said, wrongs, gones in (
            (0, [], 0, 0), (1, [], 1, 0), (105, [warn("BackupPermissionError", "folder/a: no")], 1, 0),
            (107, [gone], 0, 1), (100, [warn("FileChangedWarning", "folder/a: file changed while we backed it up")], 1, 0),
            (1, [warn("", "something new")], 1, 0),
        ):
            backup.borg = lambda *_, **__: (code, said)
            _, went, wrong = backup.create("/x", ["folder"])
            self.assertEqual((len(wrong), len(went)), (wrongs, gones), (code, said))
        for code in (2, -9, 128, 143):
            backup.borg = lambda *_, **__: (code, [])
            with self.assertRaises(backup.Problem):
                backup.create("/x", ["folder"])


class SelfTest(unittest.TestCase):
    def report(self, status, kind=2, ended=0, log=True):
        table = [{"type": {"value": kind}, "status": {"value": ended}}] if log else []
        return {"ata_smart_data": {"self_test": {"status": {"value": status}}},
                "ata_smart_self_test_log": {"standard": {"table": table}}}

    def test_only_a_long_one_that_ended_well_may_format(self):
        self.assertIsNone(formatter.self_test(self.report(0)))
        for left in range(16):
            self.assertIn("still runs", formatter.self_test(self.report(0xF0 + left)))
        for report in (
            self.report(41), self.report(39), self.report(0x70), self.report(0, kind=1), self.report(0, ended=0x71),
            self.report(0, ended=0x29), self.report(0, log=False), {}, {"ata_smart_data": {}}, {"ata_smart_data": None},
        ):
            self.assertTrue(formatter.self_test(report), report)


class Heat(unittest.TestCase):
    """What a run may not go on with. Each list is what one sensor says, look by look."""

    def why(self, *looks, limit=90, gone=False):
        said, asked = list(looks), []
        def watched(*_):
            asked.append(1)
            return [] if gone and len(asked) > 1 else [("it", lambda: said.pop(0), limit)]
        smart.watched, real = watched, smart.watched
        self.addCleanup(setattr, smart, "watched", real)
        return smart.heat({}, "x", lambda _: None)

    def test_two_looks_decide(self):
        self.assertIsNone(self.why(90))
        self.assertIsNone(self.why(99, 80), "one peak")
        self.assertIsNone(self.why(None, 80), "one lost answer")
        self.assertIn("is 91 °C, over 90", self.why(99, 91))
        self.assertIn("cannot be read", self.why(None, None))
        self.assertIsNone(self.why(None, gone=True), "a disk that dropped off is not hot")

    def test_a_processor_without_a_sensor_or_with_a_broken_one_is_not_known(self):
        with tempfile.TemporaryDirectory() as folder:
            chip = Path(folder, "hwmon3")
            chip.mkdir()
            (chip / "name").write_text("nvme\n")
            (chip / "temp1_input").write_text("30000\n")
            self.assertIsNone(smart.cpu({"hwmon": folder}))
            (chip / "name").write_text("coretemp\n")
            (chip / "temp2_input").write_text("71000\n")
            self.assertEqual(smart.cpu({"hwmon": folder}), 71)
            (chip / "temp1_input").write_text("\n")
            self.assertIsNone(smart.cpu({"hwmon": folder}))

    def test_a_disk_that_gives_no_number_is_not_known(self):
        for said, now in (({"temperature": {"current": 41}}, 41), ({"temperature": {"current": 0}}, None), ({}, None)):
            smart.smart, real = (lambda *_, **__: said), smart.smart
            self.assertEqual(smart.of_disk("/x"), now)
            smart.smart = real


class Holds(unittest.TestCase):
    def ask(self, code, said=""):
        held = types.SimpleNamespace(path="/x", tool=lambda *_, **__: types.SimpleNamespace(returncode=code, stdout=said))
        return disks.Disk.holds(held)

    def test_only_a_clear_answer_counts(self):
        self.assertEqual(self.ask(0, "UUID=a\nTYPE=ext4\n"), {"UUID": "a", "TYPE": "ext4"})
        self.assertEqual(self.ask(2), {})
        self.assertEqual(self.ask(0, "PART_ENTRY_NUMBER=1\nPART_ENTRY_NAME=borg-one\n"), {})
        for code in (4, 8, -9):
            with self.assertRaises(disks.Problem):
                self.ask(code)


class EndOfTest(unittest.TestCase):
    def test_an_order_that_the_disk_ignores_is_said(self):
        smart.time = types.SimpleNamespace(sleep=lambda _: None)
        self.addCleanup(setattr, smart, "time", time)
        for value, said in ((25, ""), (249, smart.GOES_ON), (None, smart.GOES_ON)):
            answer = json.dumps({"ata_smart_data": {"self_test": {"status": {"value": value}}}} if value else {})
            disk = types.SimpleNamespace(path="/x", tool=lambda *_, **__: types.SimpleNamespace(returncode=0, stdout=answer))
            self.assertIn(said, smart.end_test(disk))
            self.assertEqual(bool(said), bool(smart.end_test(disk)))

    def test_every_disk_of_the_pool_is_watched_also_one_that_is_gone(self):
        config = {"idPrefix": "/no/", "idSuffix": "", "poolDisks": ["/dev/gone-1", "/dev/gone-2"], "maxCelsius": {"cpu": 90, "disk": 55, "ssd": 70}}
        found = smart.watched(config, "x")
        self.assertEqual([name for name, _, _ in found][1:], ["the pool's disk gone-1", "the pool's disk gone-2"])
        self.assertIsNone(found[1][1]())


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
        for path in (" lead", "new\nline", "end ", "a.b\t", "odd\udce9"):
            regex = backup.pattern(path).removeprefix("+ re:")
            self.assertTrue(re.search(regex, path))
            self.assertFalse(re.search(regex, path + "x"))


if __name__ == "__main__":
    backup, formatter = load(sys.argv[1]), load(sys.argv[1], "pool-backup-format")
    import pool_backup_disk as disks
    import pool_backup_smart as smart
    unittest.main(argv=sys.argv[:1], verbosity=2)
