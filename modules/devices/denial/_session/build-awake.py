"""Only a running build on outside power may hold off sleep."""
import json
import os
import select
import subprocess
import time

import dbus
import pyudev


class Locks:
    def __init__(self):
        self.fds = []

    def drop(self):
        while self.fds:
            os.close(self.fds.pop())

    def hold(self):
        if self.fds:
            return
        manager = dbus.SystemBus().get_object('org.freedesktop.login1', '/org/freedesktop/login1', introspect=False)
        inhibit = manager.get_dbus_method('Inhibit', 'org.freedesktop.login1.Manager')
        # Denial disables Suspend for a strong sleep lock. A weak lock lets
        # the same user suspend. logind handles the cover separately.
        for what, mode in [('sleep', 'block-weak'), ('handle-lid-switch', 'block')]:
            fd = inhibit(what, 'Builds', 'A build is running on external power', mode, timeout=2).take()
            os.set_inheritable(fd, False)
            self.fds.append(fd)


def allowed():
    try:
        return subprocess.run(['forgerie-launch', 'condition', 'awake'],
                              stdout=subprocess.DEVNULL, timeout=1).returncode == 0
    except subprocess.TimeoutExpired:
        return False


def follow(stream, locks):
    running = False
    monitor = None
    pending = b''
    due = 0
    while True:
        sources = [stream, *locks.fds]
        if monitor is not None:
            sources.append(monitor)
        ready, _, _ = select.select(sources, [], [], max(0, due - time.monotonic()) if running else None)
        if any(fd in ready for fd in locks.fds):
            raise RuntimeError('logind lost an inhibitor')
        if stream in ready:
            chunk = os.read(stream.fileno(), 65536)
            if not chunk:
                raise RuntimeError('launcher watch ended')
            pending += chunk
            *lines, pending = pending.split(b'\n')
            for line in lines:
                count = json.loads(line)['running']
                if type(count) is not int or count < 0:
                    raise ValueError('invalid running count')
                running = count > 0
                if not running:
                    locks.drop()
                    monitor = None
                elif monitor is None:
                    monitor = pyudev.Monitor.from_netlink(pyudev.Context())
                    monitor.filter_by(subsystem='power_supply')
                    monitor.start()
                    due = 0
        if not running:
            continue
        if monitor in ready:
            monitor.poll(timeout=0)
            due = 0
        if time.monotonic() >= due:
            if allowed():
                locks.hold()
            else:
                locks.drop()
            # Also catch a missed event or a sensor that went away.
            due = time.monotonic() + 2


if __name__ == '__main__':
    locks = Locks()
    watch = subprocess.Popen(['forgerie-launch', 'switch', 'watch', '--json'], stdout=subprocess.PIPE)
    try:
        follow(watch.stdout, locks)
    finally:
        locks.drop()
        watch.kill()
        watch.wait()
