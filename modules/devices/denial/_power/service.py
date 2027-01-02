import fcntl
import json
import sys
from pathlib import Path

import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import Gio, GLib

from limits import Limits, Range, discover

NAME = 'org.mountainous.Power1'
PATH = '/org/mountainous/Power1'


class Power(dbus.service.Object):
    def __init__(self, bus, limits):
        self.limits = limits
        self.retry = None
        self.check = None
        self.said = None
        self.poll = None
        self.learning = None
        self.observed = set()
        super().__init__(dbus.service.BusName(NAME, bus, do_not_queue=True), PATH)

        self.schedule_recovery()
        self.monitors = [self.watch(d) for d in discover(limits.root)]
        self.schedule_learning()

    def schedule_learning(self):
        # Cooling release produces no event. Sample at startup and on idle
        # writes, then twice a minute only until all baselines are known.
        idle = not self.limits.chosen and not self.limits.recovering
        try:
            unknown = idle and self.limits.learn()
        except (OSError, ValueError) as error:
            self.say(f'could not learn idle maximum: {error}')
            unknown = True
        if unknown and self.learning is None:
            self.learning = GLib.timeout_add_seconds(30, self.learn)
        elif not unknown and self.learning is not None:
            GLib.source_remove(self.learning)
            self.learning = None

    def learn(self):
        self.learning = None
        if self.check is None:
            self.schedule_learning()
        return False

    def watch(self, domain):
        # Another root program can write the same file: korri-limitsd rewrites
        # its CPU defaults every 30 s. inotify reports writes to sysfs from
        # programs, never changes the kernel makes itself, such as cooling.
        file = Gio.File.new_for_path(str(domain.maximum.resolve()))
        monitor = file.monitor_file(Gio.FileMonitorFlags.NONE, None)
        monitor.connect('changed', self.written, domain.id)
        return monitor

    def written(self, monitor, file, other, event, name):
        self.limits.learned.pop(name, None)
        self.observed.add(name)
        # cpufreq publishes a write a little later, and a writer touches every
        # policy in turn. One short wait covers both, and bounds the rate if
        # another program answers each of our writes.
        if self.check is None:
            self.check = GLib.timeout_add(100, self.reclaim)

    def schedule_poll(self):
        self.schedule_learning()
        # Keep the file debounce independent: a write should not wait for
        # the cooling timer. Kernel thermal changes produce no file event.
        if self.limits.waiting and not self.limits.recovering:
            if self.poll is None:
                self.poll = GLib.timeout_add_seconds(2, self.resume)
        elif self.poll is not None:
            GLib.source_remove(self.poll)
            self.poll = None

    def resume(self):
        self.poll = None
        if self.check is None:
            self.reclaim()
        return False

    def reclaim(self):
        self.check = None
        waiting = self.limits.waiting
        try:
            names = self.limits.reclaim(self.observed)
            # Gio dispatches on this same GLib context. settle() does not
            # pump it, so writes during the pass reach written() afterwards.
            self.observed.clear()
            if waiting != self.limits.waiting:
                self.Changed(self.GetState())
            if names:
                self.say(f'another program raised {", ".join(names)}; lowered again')
        except (OSError, ValueError) as error:
            self.say(f'could not hold the level: {error}')
            self.schedule_recovery()
            if not self.limits.recovering:
                self.check = GLib.timeout_add_seconds(2, self.reclaim)
        self.schedule_poll()
        return False

    def say(self, message):
        # The same writer returns every 30 s. Log a change, not each repeat.
        if message != self.said:
            self.said = message
            print(message, file=sys.stderr, flush=True)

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
        self.schedule_learning()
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
            state = json.dumps(self.limits.apply(Range(level, cpuLow, cpuHigh, gpuLow, gpuHigh), self.observed))
            self.observed.clear()
        except (OSError, ValueError) as error:
            self.schedule_recovery()
            self.schedule_poll()
            raise dbus.DBusException(str(error), name=NAME + '.Failed') from error
        self.schedule_poll()
        self.Changed(state)
        return state

    @dbus.service.method(NAME, in_signature='', out_signature='s')
    def Reset(self):
        try:
            self.limits.restore()
        except (OSError, ValueError) as error:
            self.schedule_recovery()
            self.schedule_poll()
            raise dbus.DBusException(str(error), name=NAME + '.Failed') from error
        state = self.GetState()
        self.schedule_poll()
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
