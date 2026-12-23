"""Exercise the accepted-stream contract without access to running daemons."""
import os
import runpy
import socket
import subprocess
import sys
import unittest


class Activation(unittest.TestCase):
    def test_only_expected_process_can_own_stream(self):
        peer = runpy.run_path('media-custody-activation.py')['require_peer']
        left, right = socket.socketpair()
        with left, right:
            peer(left, os.getuid(), os.getpid())
            for uid, pid in [(os.getuid() + 1, os.getpid()), (os.getuid(), os.getpid() + 1)]:
                with self.assertRaises(PermissionError):
                    peer(left, uid, pid)

    def test_unknown_and_enabled_acquisition_block_admission(self):
        check = runpy.run_path('media-custody-activation.py')['require_maintenance']
        check({'acquisitionSettings': {'enabled': False}, 'activeJobRuns': []})
        for data in [{}] + [{'activeJobRuns': [], 'acquisitionSettings': {'enabled': value}} for value in (True, None, 0)]:
            with self.assertRaises(ValueError):
                check(data)

    def test_unknown_or_active_native_job_snapshot_blocks_admission(self):
        check = runpy.run_path("media-custody-activation.py")["require_maintenance"]
        snapshot = {"acquisitionSettings": {"enabled": False}}
        for missing in [snapshot, dict(snapshot, activeJobRuns=None), dict(snapshot, activeJobRuns=[{"id":"busy"}])]:
            with self.assertRaises(ValueError):
                check(missing)

    def test_wrong_peer_receives_no_permission_on_inherited_stdin(self):
        client, accepted = socket.socketpair()
        with client, accepted:
            result = subprocess.run([sys.executable, 'media-custody-activation.py', 'accept',
                                     'media-custody.py', 'unused'], stdin=accepted,
                                    capture_output=True, timeout=6)
            accepted.close()
            client.settimeout(1)
            self.assertEqual(client.recv(128), b'')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b'custody refused', result.stderr)


if __name__ == '__main__':
    unittest.main()
