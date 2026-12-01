"""Run with python3 to check the NixOS-specific script changes off-device."""

import os
from pathlib import Path
import runpy
import tempfile
import unittest


PORT = Path(__file__).parent


class PortTest(unittest.TestCase):
    def test_no_droidloom_leaves_linux_wakeup_sources_alone(self):
        net = runpy.run_path(str(PORT / 'sleep/nx809j-sleep'))['android_net']
        with tempfile.TemporaryDirectory() as directory:
            wakeup = Path(directory, 'wakeup')
            wakeup.write_text('enabled')
            net.__globals__.update(
                DROIDLOOM_SOCKET=str(Path(directory, 'absent.sock')),
                IPA_WAKEUP=str(wakeup),
                ALARM_WAKEUP=str(wakeup),
            )
            net(False, cable=False)
            self.assertEqual(wakeup.read_text(), 'enabled')

    def test_location_rules_use_only_valid_user_settings(self):
        privacy = runpy.run_path(str(PORT / 'privacy/nx809j-privacy-system'))
        switched_off = privacy['switched_off']
        with tempfile.TemporaryDirectory() as directory:
            switched_off.__globals__['USERS'] = directory
            settings = Path(directory, f'{os.getuid()}.json')
            settings.write_text('{"apps":{"location":{"org.gnome.Maps":false}}}')
            self.assertIn('[org.gnome.Maps]\nallowed=false',
                          privacy['geoclue_rules'](switched_off()))
            settings.write_text('{"apps":true}')
            self.assertEqual(switched_off(), set())
            settings.unlink()
            os.mkfifo(settings)
            self.assertEqual(switched_off(), set())


if __name__ == '__main__':
    unittest.main()
