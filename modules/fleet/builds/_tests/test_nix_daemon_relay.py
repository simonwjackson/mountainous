"""Tests for modules/fleet/builds/nix-daemon-relay.py. Usage: python3 test_nix_daemon_relay.py RELAY

A fake daemon and a fake Nix process repeat how the two block each other: the
daemon writes its log lines before it reads on, and the Nix process sends a
whole path before it reads a line.
"""

import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

RELAY = Path(sys.argv.pop(1)).resolve()
LOG = 4 * 1024 * 1024  # more than any socket buffer holds
PATH = 8 * 1024 * 1024

# Sends PATH bytes to the daemon, then reads the log, then says how much came.
NIX = f"""
import os, socket, sys
s = socket.socket(socket.AF_UNIX)
s.connect(os.environ["NIX_DAEMON_SOCKET_PATH"])
s.sendall(b"p" * {PATH})
s.shutdown(socket.SHUT_WR)
got = 0
while data := s.recv(65536):
    got += len(data)
sys.stdout.write(f"{{got}} " + sys.stdin.read())
"""


def read(connection, count):
    while count > 0 and (data := connection.recv(min(count, 65536))):
        count -= len(data)
    return count


class Relay(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.path = self.folder.name + "/daemon"
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(self.path)
        self.server.listen(8)
        self.env = os.environ | {"NIX_DAEMON_SOCKET_PATH": self.path}

    def tearDown(self):
        self.server.close()
        self.folder.cleanup()

    def serve(self, talk):
        def one():
            connection, _ = self.server.accept()
            with connection:
                try:
                    talk(connection)
                except OSError:
                    pass

        threading.Thread(target=one, daemon=True).start()

    def logs_before_it_reads(self, connection):
        read(connection, 1000)
        connection.sendall(b"l" * LOG)
        self.assertEqual(read(connection, PATH - 1000), 0)

    def relay(self, *command, **options):
        return subprocess.run(
            [sys.executable, str(RELAY), *command], env=self.env, capture_output=True, **options
        )

    def test_without_the_relay_both_sides_wait(self):
        self.serve(self.logs_before_it_reads)
        with self.assertRaises(subprocess.TimeoutExpired):
            subprocess.run([sys.executable, "-c", NIX], env=self.env, input=b"", timeout=3)

    def test_the_relay_lets_one_side_go_on(self):
        self.serve(self.logs_before_it_reads)
        result = self.relay(sys.executable, "-c", NIX, input=b"end", timeout=30)
        self.assertEqual((result.returncode, result.stdout), (0, f"{LOG} end".encode()))

    def test_a_log_that_goes_out_while_a_path_comes_in(self):
        # The same wait one step further out, between the client and Nix.
        script = f"import sys; sys.stdout.write('l' * {LOG}); sys.stdout.flush(); print(len(sys.stdin.read()))"
        process = subprocess.Popen(
            [sys.executable, str(RELAY), sys.executable, "-c", script],
            env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        )
        killer = threading.Timer(30, process.kill)
        killer.start()
        process.stdin.write(b"p" * PATH)
        process.stdin.close()
        output = process.stdout.read()
        killer.cancel()
        process.stdout.close()
        self.assertEqual(process.wait(), 0)
        self.assertEqual(output[LOG:].strip(), str(PATH).encode())

    def test_a_slow_reader_holds_the_sender_back(self):
        sent = []

        def flood(connection):
            for _ in range(64):
                connection.sendall(b"o" * 1024 * 1024)
                sent.append(1)

        self.serve(flood)
        script = (
            "import os, socket, time\n"
            "s = socket.socket(socket.AF_UNIX); s.connect(os.environ['NIX_DAEMON_SOCKET_PATH'])\n"
            "time.sleep(2)\n"
        )
        self.relay(sys.executable, "-c", script, input=b"", timeout=30)
        self.assertLess(len(sent), 8)

    def test_exit_code_and_end_of_input(self):
        self.assertEqual(self.relay("sh", "-c", "cat; exit 3", input=b"x", timeout=30).stdout, b"x")
        self.assertEqual(self.relay("sh", "-c", "exit 3", input=b"", timeout=30).returncode, 3)

    def test_the_command_ends_when_the_relay_is_stopped(self):
        process = subprocess.Popen(
            [sys.executable, str(RELAY), "sleep", "60"],
            env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        )
        time.sleep(1)
        process.terminate()
        self.assertEqual(process.wait(timeout=10), 128 + 15)
        process.stdin.close()
        process.stdout.close()


if __name__ == "__main__":
    unittest.main(verbosity=1)
