#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Check denial-settings-capture's merge, volatile fields and clear guards."""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import unittest

SOURCE = Path(__file__).with_name("denial-settings-capture")
loader = importlib.machinery.SourceFileLoader("denial_settings_capture", str(SOURCE))
spec = importlib.util.spec_from_loader(loader.name, loader)
capture = importlib.util.module_from_spec(spec)
loader.exec_module(capture)

DEFAULTS = {
    "version": 30,
    "appearance": {"glass": {"opacity": 0.2, "windowOpacity": 0.5}, "cursorSize": 32},
    "osk": {"predictionLanguages": ["en"]},
    "rotationLock": {"enabled": False},
}
OVERRIDES = {
    "version": 31,
    "revision": 812,
    "appearance": {"glass": {"opacity": 0.4}},
    "osk": {"predictionLanguages": ["fr"], "activePredictionLanguage": "fr"},
    "rotationLock": {"enabled": True, "orientation": 90},
    "plugins": {"denial.airplane_mode": "{\"enabled\":true}"},
}


class Capture(unittest.TestCase):
    def test_overrides_layer_into_the_defaults_without_volatile_fields(self):
        captured = capture.capture(DEFAULTS, OVERRIDES)
        self.assertEqual(
            captured,
            {
                "version": 31,
                "appearance": {"glass": {"opacity": 0.4, "windowOpacity": 0.5}, "cursorSize": 32},
                "osk": {"predictionLanguages": ["fr"]},
                "rotationLock": {"enabled": True},
            },
        )
        # The inputs are untouched.
        self.assertEqual(OVERRIDES["revision"], 812)
        self.assertEqual(DEFAULTS["appearance"]["glass"]["opacity"], 0.2)

    def test_volatile_fields_are_kept_apart(self):
        _, volatile = capture.split_volatile(OVERRIDES)
        self.assertEqual(
            volatile,
            {
                "revision": 812,
                "rotationLock": {"orientation": 90},
                "osk": {"activePredictionLanguage": "fr"},
                "plugins": {"denial.airplane_mode": "{\"enabled\":true}"},
            },
        )
        _, none = capture.split_volatile({"version": 30, "osk": {"autocorrect": True}})
        self.assertEqual(none, {})

    def test_rendering_matches_deniald(self):
        text = capture.render({"b": 1.0, "a": {"d": [], "c": 0.5099999904632568}})
        self.assertEqual(
            text,
            '{\n  "a": {\n    "c": 0.5099999904632568,\n    "d": []\n  },\n  "b": 1.0\n}\n',
        )
        self.assertEqual(json.loads(text)["b"], 1.0)

    def test_the_repo_defaults_hold_no_volatile_fields(self):
        defaults = json.loads(capture.DEFAULTS.read_text())
        _, volatile = capture.split_volatile(defaults)
        self.assertEqual(volatile, {})
        self.assertEqual(capture.render(defaults), capture.DEFAULTS.read_text())


class ClearPhone(unittest.TestCase):
    def setUp(self):
        self.commands = []
        self.deployed = json.dumps(DEFAULTS).encode()
        self.marker = b"1\n"
        original = capture.run_phone

        def fake(host, command, stdin=None):
            self.commands.append((command, stdin))
            if command.startswith("cat ") and capture.SYSTEM_FILE in command:
                return self.deployed
            if "pgrep" in command:
                return self.marker
            return b""

        capture.run_phone = fake
        self.addCleanup(setattr, capture, "run_phone", original)

    def clear(self, overrides):
        raw = json.dumps(overrides).encode()
        return capture.clear_phone("root@asama", raw, overrides, DEFAULTS)

    def test_keeps_only_the_volatile_fields(self):
        kept = self.clear({"version": 30, "revision": 5, "rotationLock": {"enabled": False, "orientation": 0}})
        self.assertEqual(kept, {"revision": 5, "rotationLock": {"orientation": 0}})
        command, stdin = self.commands[-1]
        self.assertIn("runuser -u simon", command)
        self.assertEqual(json.loads(stdin), kept)

    def test_refuses_uncaptured_settings(self):
        with self.assertRaisesRegex(capture.Stop, "capture and deploy"):
            self.clear({"appearance": {"cursorSize": 48}})
        self.assertFalse(any("runuser" in command for command, _ in self.commands))

    def test_refuses_before_the_deploy(self):
        self.deployed = b'{"version": 30}'
        with self.assertRaisesRegex(capture.Stop, "deploy first"):
            self.clear({"revision": 5})

    def test_refuses_a_deniald_without_the_layer(self):
        self.marker = b"0\n"
        with self.assertRaisesRegex(capture.Stop, "restart Denial"):
            self.clear({"revision": 5})

    def test_refuses_a_missing_file(self):
        with self.assertRaisesRegex(capture.Stop, "nothing to clear"):
            capture.clear_phone("root@asama", b"", {}, DEFAULTS)


if __name__ == "__main__":
    unittest.main()
