"""Usage: python3 test_btrfs_room.py SCRIPT. A folder stands in for /sys/fs/btrfs."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = sys.argv.pop(1)
GB = 10**9


class Room(unittest.TestCase):
    def run_with(self, size, data, meta_used, meta_total, copies=2, reserve=521928704):
        with tempfile.TemporaryDirectory() as root:
            fs = Path(root) / "b377d4db-0edc-4685-baab-ef3a975bc655"
            for kind, used, total, disk in (
                ("data", data, data, data),
                ("metadata", meta_used, meta_total, meta_total * copies),
                ("system", 49152, 8388608, 16777216),
            ):
                folder = fs / "allocation" / kind
                folder.mkdir(parents=True)
                for name, value in (("bytes_used", used), ("total_bytes", total), ("disk_total", disk)):
                    (folder / name).write_text(f"{value}\n")
            (fs / "allocation" / "global_rsv_size").write_text(f"{reserve}\n")
            (fs / "devices" / "sda2").mkdir(parents=True)
            (fs / "devices" / "sda2" / "size").write_text(f"{size // 512}\n")
            (Path(root) / "features").mkdir()
            return subprocess.run([sys.executable, SCRIPT, root], capture_output=True, text=True)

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
