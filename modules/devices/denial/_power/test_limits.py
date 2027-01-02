import json
import multiprocessing
import tempfile
import unittest
from pathlib import Path

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

from limits import Limits, Range
from delayed_tests import DelayedTests
from cooling_tests import CoolingTests
from baseline_tests import BaselineTests
from waiting_tests import WaitingTests
from outside_tests import OutsideTests
from service import NAME, PATH, Power


# Captured normal frequencies on asama and daisen, in kHz.
CLOCKS = json.loads(Path(__file__).with_name('clocks.json').read_text())


def serve(limits, ready):
    DBusGMainLoop(set_as_default=True)
    service = Power(dbus.SessionBus(), limits)
    ready.set()
    GLib.MainLoop().run()


class PowerTests(BaselineTests, WaitingTests, CoolingTests, DelayedTests, OutsideTests, unittest.TestCase):
    def device(self, host='asama'):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.maxima = {}
        self.cooling = {}
        for name, clocks in CLOCKS[host].items():
            gpu = name == 'gpu'
            device = self.root / 'class/thermal' / f'cooling_device{len(self.cooling)}'
            device.mkdir(parents=True)
            kind = 'devfreq-3d00000.gpu' if gpu else 'cpufreq-cpu' + name[6:]
            (device / 'type').write_text(kind)
            self.cooling[name] = device / 'cur_state'
            self.cooling[name].write_text('0')
            path = self.root / ('class/devfreq/3d00000.gpu' if gpu else 'devices/system/cpu/cpufreq/' + name)
            path.mkdir(parents=True)
            prefix = '' if gpu else 'scaling_'
            values = [str(khz * (1000 if gpu else 1)) for khz in clocks]
            (path / (prefix + 'available_frequencies')).write_text(' '.join(reversed(values)))
            (path / (prefix + 'min_freq')).write_text(values[0])
            self.maxima[name] = path / (prefix + 'max_freq')
            self.maxima[name].write_text(values[-1] + '\n')
            if name == 'policy6':
                (path / 'scaling_boost_frequencies').write_text('4512000 4608000')
        return Limits(self.root, self.root / 'journal')

    def contents(self):
        return {p: p.read_text() for p in self.root.rglob('*') if p.is_file()}

    def test_devices(self):
        for host, clocks in CLOCKS.items():
            limits = self.device(host)
            original = self.contents()
            for domain in limits.apply(Range(0))['domains']:
                self.assertEqual(domain['steps'], clocks[domain['id']])
                self.assertEqual(domain['current'], domain['steps'][0])
            for domain in limits.apply(Range(50, 20, 75, 80, 100))['domains']:
                low, high = (80, 100) if domain['id'] == 'gpu' else (20, 75)
                minimum = domain['steps'][0]
                actual = 100 * (domain['current'] - minimum) / (domain['baseline'] - minimum)
                self.assertTrue(low <= actual <= high)
            Limits(self.root, self.root / 'journal').restore()
            self.assertEqual(self.contents(), original)

    def test_partial_write(self):
        limits = self.device()
        limits.apply(Range(75))
        before = self.contents()
        self.maxima['gpu'].chmod(0o444)
        with self.assertRaises(PermissionError):
            limits.apply(Range(0))
        self.assertEqual(self.contents(), before)
        self.assertEqual(limits.state()['level'], 75)

    def test_external_limits(self):
        limits = self.device()
        self.maxima['policy6'].write_text('3129600')
        with self.assertRaisesRegex(ValueError, 'already capped'):
            limits.apply(Range(100, 90, 100, 50, 50))
        self.assertFalse(limits.journal.exists())
        self.maxima['policy6'].write_text('4396800')
        state = limits.apply(Range(100, 90, 100, 50, 50))
        self.assertEqual(state['domains'][2]['current'], 646000)
        self.maxima['gpu'].write_text('160000000')
        with self.assertRaises(ValueError):
            limits.apply(Range())
        limits.restore()
        self.assertEqual(self.maxima['gpu'].read_text(), '160000000')

    def test_optional_membership(self):
        limits = self.device()
        related = self.maxima['policy0'].parent / 'related_cpus'
        self.assertEqual(limits.state()['domains'][0]['cpus'], [])
        related.write_text('not a CPU')
        self.assertEqual(limits.state()['domains'][0]['cpus'], [])
        related.unlink()
        related.mkdir()
        self.assertEqual(limits.apply(Range(60))['domains'][0]['cpus'], [])

    def test_bus(self):
        limits = self.device('daisen')
        (self.maxima['policy0'].parent / 'related_cpus').write_text('10 2  0\n')
        ready = multiprocessing.Event()
        child = multiprocessing.Process(target=serve, args=(limits, ready))
        child.start()
        self.addCleanup(child.join, 5)
        self.addCleanup(child.terminate)
        self.assertTrue(ready.wait(5))
        DBusGMainLoop(set_as_default=True)
        proxy = dbus.Interface(dbus.SessionBus().get_object(NAME, PATH), NAME)
        changed = []
        proxy.connect_to_signal('Changed', lambda payload: changed.append(json.loads(payload)))
        initial = json.loads(proxy.GetState())
        self.assertFalse(initial['active'])
        self.assertEqual(initial['domains'][0]['cpus'], [0, 2, 10])
        self.assertNotIn('cpus', initial['domains'][-1])
        with self.assertRaises(dbus.DBusException):
            proxy.Apply(50, 90, 10, 0, 100)
        state = json.loads(proxy.Apply(0, 0, 100, 0, 100))
        self.assertTrue(state['active'])
        self.assertEqual(state['domains'][-1]['current'], 220000)
        self.assertEqual(state['domains'][0]['cpus'], [0, 2, 10])
        reset = json.loads(proxy.Reset())
        self.assertEqual(reset, initial)
        loop = GLib.MainLoop()
        GLib.timeout_add(200, loop.quit)
        loop.run()
        self.assertEqual(changed, [state, reset])


if __name__ == '__main__':
    unittest.main(verbosity=2)
