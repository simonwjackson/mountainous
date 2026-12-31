import fcntl
import json
import sys
from pathlib import Path

import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

from limits import Limits, Range

NAME = 'org.mountainous.Power1'
PATH = '/org/mountainous/Power1'


class Power(dbus.service.Object):
    def __init__(self, bus, limits):
        self.limits = limits
        self.retry = None
        super().__init__(dbus.service.BusName(NAME, bus, do_not_queue=True), PATH)

        self.schedule_recovery()

    def schedule_recovery(self):
        if self.limits.recovering and self.retry is None:
            self.retry = GLib.timeout_add_seconds(2, self.recover)

    def recover(self):
        # Reset may have succeeded manually since the last timeout. Never
        # restore a fresh Apply just because an older timeout is still armed.
        if self.limits.recovering:
            try:
                self.limits.restore()
                self.Changed(self.GetState())
            except (OSError, ValueError):
                return True
        self.retry = None
        return False

    @dbus.service.signal(NAME, signature='s')
    def Changed(self, state):
        pass

    @dbus.service.method(NAME, in_signature='', out_signature='s')
    def GetState(self):
        return json.dumps(self.limits.state())

    @dbus.service.method(NAME, in_signature='uuuuu', out_signature='s')
    def Apply(self, level, cpuLow, cpuHigh, gpuLow, gpuHigh):
        try:
            state = json.dumps(self.limits.apply(Range(level, cpuLow, cpuHigh, gpuLow, gpuHigh)))
        except (OSError, ValueError) as error:
            self.schedule_recovery()
            raise dbus.DBusException(str(error), name=NAME + '.Failed') from error
        self.Changed(state)
        return state

    @dbus.service.method(NAME, in_signature='', out_signature='s')
    def Reset(self):
        try:
            self.limits.restore()
        except (OSError, ValueError) as error:
            self.schedule_recovery()
            raise dbus.DBusException(str(error), name=NAME + '.Failed') from error
        state = self.GetState()
        self.Changed(state)
        return state


def run(root, journal, mode):
    # Hold the lock from before reading the journal until the sole owner
    # exits. A queued recovery yields to a running service, not vice versa.
    with journal.with_suffix('.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if mode == '--recover':
                return
            raise
        limits = Limits(root, journal)
        if mode in ('--restore', '--recover'):
            limits.restore()
            return
        DBusGMainLoop(set_as_default=True)
        service = Power(dbus.SystemBus(), limits)
        GLib.MainLoop().run()


if __name__ == '__main__':
    run(Path('/sys'), Path('/run/power-limits/restore.json'), sys.argv[1] if len(sys.argv) > 1 else '')
