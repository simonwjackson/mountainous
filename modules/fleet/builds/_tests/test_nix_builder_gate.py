"""Tests for modules/fleet/builds/nix-builder-gate.py. Usage: python3 test_nix_builder_gate.py GATE

Fake `ip` and `ping` commands on PATH stand in for the network. Temporary
folders stand in for /sys/class/power_supply, /proc, /var/lib and /run.
"""

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest

GATE = Path(sys.argv.pop(1)).resolve()
HOME = "aa:bb:cc:dd:ee:01"
CAFE = "aa:bb:cc:dd:ee:99"


class Gate(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name in ("ip", "ping"):
            script = self.bin / name
            script.write_text(
                "#!/bin/sh\n"
                f'[ "$(basename "$0")" = ping ] && {{ cp "{self.root}/arp-after-ping" "{self.root}/arp" 2>/dev/null; exit 0; }}\n'
                f'case "$*" in *route*) cat "{self.root}/route";; *neigh*) cat "{self.root}/arp" 2>/dev/null;; esac\n'
            )
            script.chmod(script.stat().st_mode | stat.S_IEXEC)
        (self.root / "power" / "AC").mkdir(parents=True)
        (self.root / "power" / "AC" / "type").write_text("Mains\n")
        (self.root / "power" / "BAT1").mkdir()
        (self.root / "power" / "BAT1" / "type").write_text("Battery\n")
        (self.root / "proc").mkdir()
        (self.root / "config.json").write_text(json.dumps({"mode": "home", "homeMacs": [HOME.upper()]}))
        self.network(HOME)
        self.power(True)

    def tearDown(self):
        shutil.rmtree(self.root)

    def network(self, mac, metric_routes=None):
        if mac is None:
            (self.root / "route").write_text("")
            (self.root / "arp").write_text("")
            return
        (self.root / "route").write_text(
            metric_routes or "default via 192.168.1.1 dev eth0 proto dhcp src 192.168.1.5 metric 100\n"
        )
        (self.root / "arp").write_text(f"192.168.1.1 lladdr {mac} REACHABLE\n")

    def power(self, mains):
        (self.root / "power" / "AC" / "online").write_text("1\n" if mains else "0\n")

    def gate(self, *args, expect=0):
        env = dict(os.environ)
        env.update(
            PATH=f"{self.bin}:{env['PATH']}",
            NIX_BUILDER_GATE_CONFIG=str(self.root / "config.json"),
            NIX_BUILDER_GATE_STATE=str(self.root / "state"),
            NIX_BUILDER_GATE_RUN=str(self.root / "run"),
            NIX_BUILDER_GATE_POWER=str(self.root / "power"),
            NIX_BUILDER_GATE_PROC=str(self.root / "proc"),
            NIX_BUILDER_GATE_DAEMON="true",
            NIX_BUILDER_GATE_CONDITION=str(self.root / "condition"),
            NIX_BUILDER_GATE_SWITCH=str(self.root / "switch.json"),
        )
        # The pipes end only when nobody has them open any more: what the gate leaves running must not.
        result = subprocess.run(
            [sys.executable, str(GATE), *args], capture_output=True, text=True, env=env, timeout=10
        )
        self.assertEqual(result.returncode, expect, result.stderr)
        return result

    def status(self):
        state = json.loads(self.gate("status", "--json").stdout)
        on_disk = json.loads((self.root / "run" / "state.json").read_text())
        self.assertEqual(state, on_disk)
        return state

    def test_home_on_mains_accepts(self):
        state = self.status()
        self.assertEqual((state["accepting"], state["reason"], state["location"]), (True, "home", "home"))

    def test_home_on_battery_refuses(self):
        self.power(False)
        state = self.status()
        self.assertEqual((state["accepting"], state["reason"], state["power"]), (False, "battery", "battery"))

    def test_away_refuses_even_on_mains(self):
        self.network(CAFE)
        self.assertEqual(self.status()["reason"], "away")

    def test_no_route_refuses(self):
        self.network(None)
        state = self.status()
        self.assertEqual((state["accepting"], state["reason"], state["location"]), (False, "no-network", "unknown"))

    def test_lowest_metric_route_decides(self):
        self.network(HOME, "default via 10.0.0.1 dev wlo1 metric 600\ndefault via 192.168.1.1 dev eth0 metric 100\n")
        self.assertEqual(self.status()["location"], "home")

    def test_missing_arp_entry_is_resolved_by_one_ping(self):
        (self.root / "arp").write_text("")
        (self.root / "arp-after-ping").write_text(f"192.168.1.1 lladdr {HOME} REACHABLE\n")
        self.assertEqual(self.status()["location"], "home")

    def launcher(self, answers=True):
        """The launcher's part that the gate uses: `accept`, which writes the switch down."""
        self.condition(
            f"""[ "$1" = accept ] || exit 0
{"" if answers else "exit 69"}
case $2 in on) v=true;; off) v=false;; auto) v=null;; esac
echo "$*" >> "{self.root}/accepts"
printf '{{"by_hand": %s, "text": null, "frozen": false}}' $v > "{self.root}/switch.json" """
        )

    def hand(self, value, frozen=False):
        (self.root / "switch.json").write_text(json.dumps({"by_hand": value, "frozen": frozen}))

    def old_choice(self, value):
        (self.root / "state").mkdir(exist_ok=True)
        (self.root / "state" / "choice.json").write_text(json.dumps({"choice": value, "mac": HOME}))

    def test_set_asks_the_launcher_and_its_switch_stays_at_another_router(self):
        self.launcher()
        self.gate("set", "off")
        self.assertEqual(self.status()["reason"], "choice-off")
        self.network(CAFE)
        self.assertEqual(self.status()["reason"], "choice-off")
        self.gate("set", "on")
        state = self.status()
        self.assertEqual((state["accepting"], state["reason"], state["location"]), (True, "choice-on", "away"))
        self.power(False)
        self.assertTrue(self.status()["accepting"])
        self.gate("set", "default")
        self.assertEqual((self.status()["reason"], self.status()["choice"]), ("away", None))
        words = (self.root / "accepts").read_text().splitlines()
        self.assertEqual([w.split(" --why")[0] for w in words], ["accept off", "accept on", "accept auto"])

    def test_what_is_set_at_the_launcher_counts_here(self):
        self.hand(False)
        self.assertEqual(self.status()["reason"], "choice-off")
        self.hand(True, frozen=True)
        self.assertEqual(self.status()["reason"], "choice-off")
        self.hand(True)
        self.power(False)
        self.assertEqual(self.status()["reason"], "choice-on")
        (self.root / "switch.json").unlink()
        self.assertEqual(self.status()["reason"], "battery")

    def test_a_switch_that_cannot_be_read_is_off(self):
        good = {"by_hand": None, "frozen": False}
        for text in ("", "half a fi", "[]", "null", "{}", '{"by_hand": 1, "frozen": false}', '{"by_hand": "on", "frozen": false}',
                     '{"by_hand": true, "frozen": "no"}', '{"by_hand": null, "frozen": 0}'):
            (self.root / "switch.json").write_text(text)
            state = self.status()
            self.assertEqual((state["accepting"], state["reason"]), (False, "choice-off"), text)
            self.gate("serve", expect=1)
        (self.root / "switch.json").write_bytes(b"\xff\xfe")
        self.assertFalse(self.status()["accepting"])
        (self.root / "switch.json").unlink()
        (self.root / "switch.json").mkdir()
        self.assertFalse(self.status()["accepting"], "there, and no file")
        (self.root / "switch.json").rmdir()
        self.assertEqual(self.status()["reason"], "home", "none there: nobody switched")
        (self.root / "switch.json").write_text(json.dumps(good))
        self.assertEqual(self.status()["reason"], "home")

    def test_a_builder_that_always_accepts_can_be_switched_off(self):
        self.launcher()
        self.rule(mode="always")
        self.assertEqual(self.status()["reason"], "always")
        self.gate("set", "off")
        self.assertEqual(self.status()["reason"], "choice-off")
        self.gate("serve", expect=1)
        self.gate("set", "on")
        self.assertEqual((self.status()["accepting"], self.status()["reason"]), (True, "always"))
        self.gate("set", "default")
        self.assertEqual(self.status()["reason"], "always")

    def test_a_launcher_that_says_yes_and_does_nothing_is_a_failure(self):
        self.condition("exit 0")
        self.hand(None)
        self.assertIn("still says automatic", self.gate("set", "off", expect=1).stderr)
        self.hand(True)
        self.assertIn("still says on", self.gate("set", "default", expect=1).stderr)
        # And nothing of the gate's own time is lost by it.
        self.old_choice("off")
        self.assertEqual(self.status()["choice"], "off")
        self.assertTrue((self.root / "state" / "choice.json").exists())

    def test_the_two_switches_become_one(self):
        # The gate's, the launcher's, and what both together are.
        cases = [
            ("on", None, None), ("on", True, "on"), ("on", False, "off"),
            ("off", None, "off"), ("off", True, "off"), ("off", False, "off"),
        ]
        for old, hand, want in cases:
            # While the launcher does not answer: the same, and nothing is lost.
            self.launcher(answers=False)
            self.old_choice(old)
            self.hand(hand)
            self.assertEqual(self.status()["choice"], want, (old, hand))
            self.assertTrue((self.root / "state" / "choice.json").exists())
            self.launcher()
            self.assertEqual(self.status()["choice"], want, (old, hand))
            self.assertFalse((self.root / "state" / "choice.json").exists())
            self.assertEqual(json.loads((self.root / "state" / "choice.json.before").read_text())["choice"], old)
            self.assertEqual(self.status()["choice"], want, (old, hand))

    def test_a_session_never_waits_for_the_carry_over(self):
        self.old_choice("off")
        self.condition("sleep 30")
        began = time.monotonic()
        self.gate("serve", expect=1)
        self.assertLess(time.monotonic() - began, 5)

    def test_set_without_a_launcher_changes_nothing_and_says_so(self):
        self.assertIn("does not answer", self.gate("set", "off", expect=1).stderr)
        self.assertEqual(self.status()["reason"], "home")

    def rule(self, **more):
        (self.root / "config.json").write_text(json.dumps({"mode": "home", "homeMacs": [HOME], **more}))

    def test_the_setting_says_which_rule_decides(self):
        said = {"version": 1, "yes": False, "reason": "battery-hot", "words": "its battery has 46 °C"}
        self.condition(f"echo '{json.dumps(said)}'; exit 1")
        self.assertEqual(self.status()["reason"], "home")
        self.rule(rule="condition")
        state = self.status()
        self.assertEqual((state["accepting"], state["reason"], state["words"]), (False, "condition", said["words"]))
        self.gate("serve", expect=1)
        for script in ("exit 0", "echo '{}'", "kill -9 $$", "echo '{\"version\": 2, \"yes\": true, \"reason\": \"fine\", \"words\": \"\"}'"):
            self.condition(script)
            self.assertFalse(self.status()["accepting"], script)
        (self.root / "condition").unlink()
        self.assertFalse(self.status()["accepting"], "a missing program is a no")
        said.update(yes=True, reason="fine")
        self.condition(f"echo '{json.dumps(said)}'")
        self.power(False)
        self.assertTrue(self.status()["accepting"], "the gate's own rule does not count")
        self.rule(rule="own")
        self.assertFalse(self.status()["accepting"], "the way back")

    def test_nothing_is_compared_when_the_setting_says_so(self):
        self.condition(f'echo "$*" > "{self.root}/told"')
        self.rule(compare=False)
        self.gate("serve")
        time.sleep(0.5)
        self.assertFalse((self.root / "told").exists())

    def test_serve_refuses_and_records_no_session(self):
        self.network(CAFE)
        result = self.gate("serve", expect=1)
        self.assertIn("away", result.stderr)
        self.assertFalse((self.root / "run" / "sessions").exists())

    def test_serve_accepts_and_runs_the_daemon(self):
        self.gate("serve")  # NIX_BUILDER_GATE_DAEMON=true exits 0
        self.assertEqual(len(list((self.root / "run" / "sessions").glob("*"))), 1)

    def condition(self, script):
        # A new file in its place: what the gate left running may still have the old one open.
        path = self.root / "condition.new"
        path.write_text(f"#!/bin/sh\n{script}\n")
        path.chmod(0o755)
        path.replace(self.root / "condition")

    def told(self):
        """What the gate told `condition`, once it has."""
        path = self.root / "told"
        until = time.monotonic() + 10
        while not path.exists() or not path.read_text().endswith("\n"):
            self.assertLess(time.monotonic(), until, "nothing was told")
            time.sleep(0.01)
        text = path.read_text().strip()
        path.unlink()
        return text

    def test_serve_tells_condition_what_it_decided(self):
        self.condition(f'echo "$*" > "{self.root}/told"')
        self.gate("serve")
        self.assertEqual(self.told(), "condition compare nix-gate yes --why home")
        self.power(False)
        self.gate("serve", expect=1)
        self.assertEqual(self.told(), "condition compare nix-gate no --why battery")
        self.hand(True)
        self.gate("status")
        self.gate("serve")
        self.assertEqual(self.told(), "condition compare nix-gate yes --why choice-on --by-hand on")

    def test_no_failure_of_condition_reaches_the_session(self):
        def times(script):
            if script is None:
                (self.root / "condition").unlink(missing_ok=True)
            else:
                self.condition(script)
            began = time.monotonic()
            good = self.gate("serve")
            self.power(False)
            bad = self.gate("serve", expect=1)
            self.power(True)
            return time.monotonic() - began, (good.stdout, good.stderr, bad.stdout, bad.stderr)

        _, without = times(None)
        noise = "echo noise; echo noise >&2; "
        for script in (noise + "exit 1", noise + "sleep 30", noise + "cat", noise + "kill -9 $$"):
            took, output = times(script)
            self.assertEqual(output, without, script)
            self.assertLess(took, 5, script)

    def test_a_condition_that_hangs_is_ended(self):
        """The review: 40 sessions left 40 waiting processes. The alarm is 20 s; here only that it is set."""
        self.condition(f'grep -E "^SigIgn|^SigBlk" /proc/$$/status > /dev/null; exec python3 -c "import signal; '
                       f'open(\'{self.root}/told\', \'w\').write(str(signal.alarm(0)) + chr(10))"')
        self.gate("serve")
        self.assertTrue(10 <= int(self.told()) <= 20)

    def test_running_counts_only_live_daemon_sessions(self):
        sessions = self.root / "run" / "sessions"
        sessions.mkdir(parents=True)
        for pid, cmdline in (("101", b"/nix/store/x-nix/bin/nix\0daemon\0--stdio\0"), ("102", b"bash\0")):
            (self.root / "proc" / pid).mkdir()
            (self.root / "proc" / pid / "cmdline").write_bytes(cmdline)
            (sessions / pid).touch()
        (sessions / "103").touch()  # gone
        self.assertEqual(self.status()["running"], 1)
        self.assertEqual(sorted(p.name for p in sessions.glob("*")), ["101"])

    def test_always_mode_ignores_network_and_power(self):
        (self.root / "config.json").write_text(json.dumps({"mode": "always"}))
        self.network(None)
        self.power(False)
        state = self.status()
        self.assertEqual((state["accepting"], state["reason"]), (True, "always"))

    def test_unknown_command_fails(self):
        self.gate("set", "maybe", expect=2)


if __name__ == "__main__":
    unittest.main(verbosity=1)
