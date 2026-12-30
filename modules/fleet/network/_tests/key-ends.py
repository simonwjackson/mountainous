"""key-ends.py as its timer runs it, with a made-up `tailscale` and a `notify` that only writes down. key-ends.py KEY-ENDS.PY"""

from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

PROGRAM = sys.argv.pop(1)


def node(name, ends=None, seen=0, online=False):
    at = lambda days: (datetime.now(timezone.utc) + timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%S.123456789Z")
    return {"DNSName": f"{name}.net.ts.net.", "HostName": name, "Online": online, "LastSeen": at(-seen)} | ({} if ends is None else {"KeyExpiry": at(ends)})


class Look(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.at = Path(folder.name)
        self.program("tailscale", 'print(open(sys.argv[0]+".json").read())')
        self.program("notify", 'open(sys.argv[0]+".told","a").write(json.dumps(sys.argv[1:])+"\\n")')

    def program(self, name, text):
        (self.at / name).write_text(f"#!{sys.executable}\nimport json,sys\n{text}\n")
        (self.at / name).chmod(0o755)

    def look(self, *peers, state="Running"):
        """The exit code, and the texts that were told."""
        (self.at / "tailscale.json").write_text(json.dumps({"BackendState": state, "Self": node("me"), "Peer": {str(i): p for i, p in enumerate(peers)}}))
        told = self.at / "notify.told"
        told.unlink(missing_ok=True)
        ran = subprocess.run([sys.executable, PROGRAM, "--tailscale", self.at / "tailscale", "--notify", self.at / "notify", "--state", self.at / "state"], capture_output=True, text=True)
        return ran.returncode, [json.loads(line)[-1] for line in told.read_text().splitlines()] if told.exists() else []

    def test_which(self):
        code, told = self.look(node("soon", 13, online=True), node("off-a-while", 5, seen=29), node("later", 15, online=True), node("dead", 5, seen=31), node("never", online=True), node("just-ended", -1, seen=1))
        self.assertEqual((code, len(told)), (0, 1))
        self.assertEqual([line.split(":")[0] for line in told[0].splitlines()[:-4]], ["just-ended", "off-a-while", "soon"])

    def test_told_once_for_each_limit(self):
        steps = [(13.5, 1), (12, 0), (7.5, 0), (6.5, 1), (3, 0), (0.5, 1), (-0.5, 1), (-1.5, 0)]
        for ends, messages in steps:
            state = self.at / "state"
            # The clock cannot be moved, so the key moves, and what was told moves with it.
            moved = (datetime.now(timezone.utc) + timedelta(days=ends)).isoformat()
            if state.exists():
                state.write_text(json.dumps({f"one {moved}": stage for stage in json.loads(state.read_text()).values()}))
            code, told = self.look(node("one", online=True) | {"KeyExpiry": moved})
            self.assertEqual((ends, code, len(told)), (ends, 0, messages))

    def test_a_new_key_begins_anew(self):
        self.assertEqual(len(self.look(node("one", 5, online=True))[1]), 1)
        self.assertEqual(len(self.look(node("one", 180, online=True))[1]), 0)
        self.assertEqual(len(self.look(node("one", 13, online=True))[1]), 1)

    def test_what_cannot_be_told_fails_and_comes_again(self):
        peer = node("one", 5, online=True)
        self.program("notify", "sys.exit(1)")
        self.assertEqual(self.look(peer), (1, []))
        self.program("notify", 'open(sys.argv[0]+".told","a").write(json.dumps(sys.argv[1:])+"\\n")')
        self.assertEqual(len(self.look(peer)[1]), 1)

    def test_a_look_that_sees_nothing_fails(self):
        self.assertEqual(self.look(), (1, []))
        self.assertEqual(self.look(node("one", 5), state="NeedsLogin"), (1, []))
        self.program("tailscale", 'print("no json")')
        self.assertEqual(self.look(node("one", 5)), (1, []))


unittest.main()
