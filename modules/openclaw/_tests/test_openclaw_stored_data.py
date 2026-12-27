"""Usage: python3 test_openclaw_stored_data.py SCRIPT FILE"""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT, FILE = sys.argv.pop(1), sys.argv.pop(1)


class StoredData(unittest.TestCase):
    def look(self, package='{"version": "2026.11.7"}', shared="= 22", assistant="= 27", released=None, more=""):
        with tempfile.TemporaryDirectory() as root:
            dist = Path(root, "dist", "deep")
            dist.mkdir(parents=True)
            if package is not None:
                Path(root, "package.json").write_text(package)
            Path(dist, "a-x1.mjs").write_text(f"const OPENCLAW_STATE_SCHEMA_VERSION{shared};{more}" if shared else "1")
            Path(dist, "b-x2.js").write_text(f"let q=1,OPENCLAW_AGENT_SCHEMA_VERSION{assistant},OPENCLAW_STATE_STRICT_SCHEMA_VERSION=3")
            Path(root, "f.json").write_text(json.dumps({"data": {"shared": 22, "assistant": 27}, "released": released}))
            done = subprocess.run([sys.executable, SCRIPT, root, f"{root}/f.json"], capture_output=True, text=True)
            self.assertNotIn("Traceback", done.stderr)
            return done.returncode, done.stdout + done.stderr

    def stops(self, words, **more):
        code, said = self.look(**more)
        self.assertEqual(code, 1, said)
        self.assertIn(words, said)

    def test_the_same_schemas_go_through(self):
        self.assertEqual(self.look()[0], 0)
        self.assertEqual(self.look(shared="=22", assistant="=27")[0], 0)

    def test_another_schema_stops(self):
        self.stops("shared 42, each assistant 48", shared="=42", assistant="=48", package='{"version": "2026.12.20"}')
        self.stops("shared 22, each assistant 28", assistant="=28")
        # An older one cannot read the data either.
        self.stops("shared 21", shared="=21")

    def test_a_release_counts_for_one_version(self):
        new = dict(shared="=42", assistant="=48")
        self.assertEqual(self.look(package='{"version": "2026.12.20"}', released="2026.12.20", **new)[0], 0)
        for other in ("2026.12.21", "2026.12.2", "2026.12.20-beta.1", "2027.1.0"):
            self.stops(other, package=json.dumps({"version": other}), released="2026.12.20", **new)

    def test_what_cannot_be_read_stops(self):
        for package in (None, "{", "{}", '{"version": null}', '{"version": ""}', "[]"):
            self.stops("version cannot be read", package=package, released="2026.11.7")
        self.stops("shared None", shared="")
        self.stops("each assistant None", assistant="=x")
        # Two that differ: nobody knows which counts.
        self.stops("shared None", more="var OPENCLAW_STATE_SCHEMA_VERSION=42;")

    def test_the_file_itself(self):
        known = json.loads(Path(FILE).read_text())
        self.assertEqual({k: type(v) for k, v in known["data"].items()}, {"shared": int, "assistant": int})
        self.assertTrue(known["released"] is None or isinstance(known["released"], str))


if __name__ == "__main__":
    unittest.main()
