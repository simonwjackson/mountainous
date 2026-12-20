import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from fixture import generate, article


class Fixture(unittest.TestCase):
    def test_generated_video_has_audio_and_one_checksummed_article(self):
        with tempfile.TemporaryDirectory() as root:
            file = generate(Path(root))
            streams = json.loads(subprocess.check_output([
                'ffprobe', '-v', 'error', '-print_format', 'json', '-show_streams', file]))
            self.assertEqual({s['codec_type'] for s in streams['streams']}, {'audio', 'video'})
            [video] = [s for s in streams['streams'] if s['codec_type'] == 'video']
            self.assertIn((video['width'], video['height']), {(1280, 720), (1920, 1080)})
            for stream in streams['streams']:
                self.assertGreaterEqual(float(stream['duration']), 60)
            data = article(file)
            self.assertIn(b'crc32=', data)
            self.assertIn(file.name.encode(), data)
            self.assertLess(len(data), 512000)
