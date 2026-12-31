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
        super().__init__(dbus.service.BusName(NAME, bus, do_not_queue=True), PATH)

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
            raise dbus.DBusException(str(error), name=NAME + '.Failed') from error
        self.Changed(state)
        return state

    @dbus.service.method(NAME, in_signature='', out_signature='s')
    def Reset(self):
        try:
            self.limits.restore()
        except (OSError, ValueError) as error:
            raise dbus.DBusException(str(error), name=NAME + '.Failed') from error
        state = self.GetState()
        self.Changed(state)
        return state


if __name__ == '__main__':
    limits = Limits(Path('/sys'), Path('/run/power-limits/restore.json'))
    limits.restore()
    if sys.argv[1:] != ['--restore']:
        DBusGMainLoop(set_as_default=True)
        service = Power(dbus.SystemBus(), limits)
        GLib.MainLoop().run()
