"""Run a Nix daemon command with a relay on both of its connections.

Usage: nix-daemon-relay.py COMMAND [ARG...]

Two Nix processes that pass a store path on can wait for each other for ever.
The receiver writes a log line for each file it cannot hard-link (its content
already has the file system's maximum of links). The sender reads those lines
only between two writes of its own (FramedSink, Nix 2.34.8). When the lines
fill the socket, the receiver waits for the sender to read, and the sender
waits for the receiver to read. About 200 such files are enough.

    client  <-- ssh -->  COMMAND  <-- unix socket -->  local nix-daemon

The relay sits on both connections. It holds back a side that sends faster
than the other reads, as a socket does, except when both sides wait: then it
takes the bytes that flow back and keeps them, so one side can go on. Only
log lines flow back while a path goes in, so what it keeps stays small.
"""

import os
import selectors
import signal
import socket
import subprocess
import sys
import tempfile

CHUNK = 256 * 1024
LIMIT = 1024 * 1024
DAEMON_SOCKET = "/nix/var/nix/daemon-socket/socket"


class Pipe:
    """One direction: bytes read from `source` that `sink` has not taken yet."""

    def __init__(self, source, sink, close_sink):
        self.source, self.sink, self.close_sink = source, sink, close_sink
        self.buffer = bytearray()
        self.ended = False  # source has no more bytes
        self.closed = False  # sink is closed
        for fd in (source, sink):
            os.set_blocking(fd, False)

    def read(self):
        try:
            data = os.read(self.source, CHUNK)
        except BlockingIOError:
            return
        except OSError:
            data = b""
        if data:
            self.buffer += data
        else:
            self.ended = True

    def write(self):
        try:
            count = os.write(self.sink, memoryview(self.buffer)[:CHUNK])
        except BlockingIOError:
            return
        except OSError:
            # Nobody reads any more: drop the rest and stop reading.
            self.buffer.clear()
            self.ended = True
            return
        del self.buffer[:count]

    def finish(self):
        if self.ended and not self.buffer and not self.closed:
            self.closed = True
            self.close_sink()


class Link:
    """A connection: `forward` goes to the daemon, `back` comes from it."""

    def __init__(self, forward, back, close):
        self.forward, self.back, self.close = forward, back, close

    def wants(self):
        """The (fd, event) pairs to wait for."""
        for pipe, other in ((self.forward, self.back), (self.back, self.forward)):
            if pipe.closed:
                continue
            if pipe.buffer:
                yield pipe.sink, selectors.EVENT_WRITE
            # Full: hold the source back, unless the other direction is stuck
            # as well. Then both ends wait for a reader, and this one yields.
            stuck = pipe is self.back and len(other.buffer) > 0
            if not pipe.ended and (len(pipe.buffer) < LIMIT or stuck):
                yield pipe.source, selectors.EVENT_READ

    def step(self, ready):
        for pipe in (self.forward, self.back):
            if pipe.buffer and (pipe.sink, selectors.EVENT_WRITE) in ready:
                pipe.write()
            if not pipe.ended and (pipe.source, selectors.EVENT_READ) in ready:
                pipe.read()
            pipe.finish()

    def done(self):
        return self.back.closed


def socket_link(client, path):
    """Join an accepted connection with a new one to the real daemon."""
    daemon = socket.socket(socket.AF_UNIX)
    daemon.connect(path)

    def end(sock):
        def close():
            try:
                sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass

        return close

    def close():
        client.close()
        daemon.close()

    return Link(
        Pipe(client.fileno(), daemon.fileno(), end(daemon)),
        Pipe(daemon.fileno(), client.fileno(), end(client)),
        close,
    )


def wait(links, listener):
    """The (fd, event) pairs that are ready. One fd may be asked for both events."""
    masks = {listener.fileno(): selectors.EVENT_READ}
    for link in links:
        for fd, event in link.wants():
            masks[fd] = masks.get(fd, 0) | event
    with selectors.PollSelector() as selector:
        for fd, mask in masks.items():
            selector.register(fd, mask)
        ready = set()
        for key, events in selector.select():
            for event in (selectors.EVENT_READ, selectors.EVENT_WRITE):
                if events & event:
                    ready.add((key.fd, event))
        return ready


def run(command, started=lambda pid: None):
    """Run the command between stdin and stdout; return its exit code."""
    real = os.environ.get("NIX_DAEMON_SOCKET_PATH", DAEMON_SOCKET)
    with tempfile.TemporaryDirectory(prefix="nix-relay-") as folder:
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(folder + "/socket")
        listener.listen(64)
        listener.setblocking(False)
        child = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            env=os.environ | {"NIX_DAEMON_SOCKET_PATH": folder + "/socket"},
        )
        started(child.pid)
        for number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            signal.signal(number, lambda *_: child.terminate())
        client = Link(
            Pipe(0, child.stdin.fileno(), child.stdin.close),
            Pipe(child.stdout.fileno(), 1, lambda: None),
            lambda: None,
        )
        links = [client]
        # The command's own output ends when it exits.
        while not client.done():
            ready = wait(links, listener)
            if (listener.fileno(), selectors.EVENT_READ) in ready:
                connection, _ = listener.accept()
                try:
                    links.append(socket_link(connection, real))
                except OSError:
                    connection.close()
            for link in list(links):
                link.step(ready)
                if link is not client and link.done():
                    link.close()
                    links.remove(link)
        for link in links[1:]:
            link.close()
        if child.poll() is None:
            child.terminate()
        return child.wait()


if __name__ == "__main__":
    code = run(sys.argv[1:])
    sys.exit(code if code >= 0 else 128 - code)
