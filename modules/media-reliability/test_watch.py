import json
import os
import tempfile
import unittest
from pathlib import Path

from watch import pipeline


class Pipeline(unittest.TestCase):
    def test_nullable_inventory_and_stale_completion_are_not_clean(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'completed').touch()
            os.utime(root / 'completed', (100, 100))
            (root / 'history.jsonl').write_text(json.dumps(dict(at=100, missing=None, problems={'import': 'bad'})))
            (root / 'alerts.json').write_text('{"import":"agent-123"}')
            self.assertIn("publication-unknown", pipeline(root, 110)[0])
            (root / "publications.json").write_text('{"agent-123":100}')
            self.assertEqual(pipeline(root, 110), ({"inventory-unknown", "import"}, {"import": "agent-123"}, {"agent-123": 100}))
            self.assertIn('worker', pipeline(root, 650)[0])
