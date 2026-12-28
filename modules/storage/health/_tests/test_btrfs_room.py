"""Usage: python3 test_btrfs_room.py SCRIPT. A folder stands in for /sys/fs/btrfs."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = sys.argv.pop(1)
GB = 10**9


class Room(unittest.TestCase):
    def run_with(self, size, data, meta_used, meta_total, copies=2, reserve=521928704, balance=None, kernel="x86_64 6.18.53"):
        with tempfile.TemporaryDirectory() as root:
            fs = Path(root) / "b377d4db-0edc-4685-baab-ef3a975bc655"
            for kind, used, total, disk in (
                ("data", data, data, data),
                ("metadata", meta_used, meta_total, meta_total * copies),
                ("system", 49152, 8388608, 16777216),
            ):
                folder = fs / "allocation" / kind
                folder.mkdir(parents=True)
                for name, value in (
                    ("bytes_used", used), ("total_bytes", total), ("disk_total", disk), ("chunk_size", 2**30),
                ):
                    (folder / name).write_text(f"{value}\n")
            (fs / "allocation" / "global_rsv_size").write_text(f"{reserve}\n")
            (fs / "devices" / "sda2").mkdir(parents=True)
            (fs / "devices" / "sda2" / "size").write_text(f"{size // 512}\n")
            (Path(root) / "features").mkdir()
            if balance is None:
                return subprocess.run([sys.executable, SCRIPT, root], capture_output=True, text=True)
            # A stand-in for `btrfs`. It gets the file that says how much the data chunks take.
            (Path(root) / "bin").mkdir()
            tool = Path(root) / "bin" / "btrfs"
            tool.write_text(f"#!{sys.executable}\nimport sys\nf = {str(fs / 'allocation/data/disk_total')!r}\n{balance}\n")
            tool.chmod(0o755)
            (Path(root) / "mounts").write_text("30 1 0:28 /@ / rw,noatime shared:1 - btrfs /dev/sda2 rw\n")
            (Path(root) / "state").mkdir()
            words = [sys.executable, SCRIPT, "--repair", "--state", f"{root}/state", "--mountinfo", f"{root}/mounts", root]
            run = lambda: subprocess.run(words, capture_output=True, text=True, env={"PATH": f"{root}/bin", "BTRFS_ROOM_REST": "0.1", "BTRFS_ROOM_KERNEL": kernel})
            self.again = None
            first = run()
            self.again = run()
            return first

    # Yakushi at 3:00 AM on 2026-12-27.
    YAKUSHI = dict(size=120256987136, data=109501743104, meta_used=5013422080, meta_total=5368709120, reserve=320536576)

    def test_yakushi_is_repaired_until_there_is_room_for_three_chunks_and_a_tenth(self):
        result = self.run_with(**self.YAKUSHI, balance="open(f, 'r+').write(str(int(open(f).read()) - 10**9)); print('Done')")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Three chunks and a tenth of the metadata, each twice: 7.4 GB, 1 GB a step.
        self.assertEqual(result.stdout.count("Done"), 8, result.stdout)
        # The launcher opens a machine above 1 GiB.
        self.assertIn("room for 4.0 GB more metadata", result.stdout)

    def test_a_repair_that_does_not_help_fails_loudly_and_is_not_tried_again_within_the_hour(self):
        result = self.run_with(**self.YAKUSHI, balance="print('Done, had to relocate 0 out of 109 chunks')")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("relocate 0"), 4, result.stdout)
        self.assertIn("almost out of room", result.stdout)
        self.assertEqual(self.again.returncode, 1)
        self.assertNotIn("repair begins", self.again.stdout)

    def test_no_balance_on_arm_with_a_kernel_that_is_not_known_to_be_mended(self):
        enough = dict(self.YAKUSHI, meta_used=4_000_000_000)
        for kernel in ("aarch64 6.18.53", "aarch64 6.18.67", "aarch64 7.2.7", "aarch64 7.3.8", "aarch64 6.12.90", "aarch64 strange"):
            for case, code in ((enough, 0), (self.YAKUSHI, 1)):
                result = self.run_with(**case, kernel=kernel, balance="print('BALANCE')")
                self.assertNotIn("BALANCE", result.stdout + self.again.stdout, kernel)
                self.assertIn("no repair: a balance is not safe on " + kernel, result.stdout)
                # The look goes on, and still fails when the room is short.
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)

    def test_a_balance_on_arm_with_a_mended_kernel_and_on_every_other_machine(self):
        for kernel in ("aarch64 6.18.68", "aarch64 6.18.70-rc1", "aarch64 7.3.9", "aarch64 7.4.0", "aarch64 7.4.2", "x86_64 6.18.53", "x86_64 7.2.7"):
            result = self.run_with(**self.YAKUSHI, kernel=kernel, balance="print('BALANCE')")
            self.assertIn("BALANCE", result.stdout, kernel)

    def test_a_balance_that_fails_ends_the_repair(self):
        result = self.run_with(**self.YAKUSHI, balance="sys.exit('ERROR: error during balancing: No space left on device')")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.count("No space left"), 1, result.stdout)

    def test_fuji_on_2026_12_26_is_fine(self):
        result = self.run_with(213672525824, 187904819200, 7095713792, 8569487360)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("room for 5.3 GB more", result.stdout)

    def test_every_chunk_given_out_and_metadata_nearly_full(self):
        # `df` would still show whatever is free inside the data chunks.
        result = self.run_with(213672525824, 196 * GB, 8 * GB, 8569487360)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("almost out of room for metadata", result.stdout)

    def test_every_chunk_given_out_but_metadata_half_empty(self):
        self.assertEqual(self.run_with(213672525824, 196 * GB, 4 * GB, 8569487360).returncode, 0)

    def test_no_btrfs(self):
        with tempfile.TemporaryDirectory() as root:
            self.assertEqual(subprocess.run([sys.executable, SCRIPT, root]).returncode, 0)


if __name__ == "__main__":
    unittest.main(verbosity=1)
