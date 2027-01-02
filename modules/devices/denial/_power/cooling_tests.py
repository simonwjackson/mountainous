import fcntl
import json
import multiprocessing
import time

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

from limits import Limits, Range
from service import NAME, PATH, Power, run


def restart(root, journal, ready):
    DBusGMainLoop(set_as_default=True)
    service = Power(dbus.SessionBus(), Limits(root, journal))
    ready.set()
    GLib.MainLoop().run()


class CoolingTests:
    def test_no_acquisition_while_masked(self):
        for host in ('asama', 'daisen'):
            limits = self.device(host)
            for name in self.cooling:
                limits = self.device(host)
                state = self.cooling[name]
                state.write_text('4')
                original = self.maxima[name].read_text()
                reply = limits.apply(Range(50))
                self.assertEqual([d['id'] for d in reply['domains'] if d['waiting']], [name])
                self.assertNotIn(name, limits.owned)
                self.assertEqual(self.maxima[name].read_text(), original)
                limits.restore()
                state.write_text('0')
            self.cooling['gpu'].unlink()
            with self.assertRaises(OSError):
                limits.apply(Range(50))
            self.assertFalse(limits.owned)

    def test_cooling_release_is_not_a_user_cap(self):
        limits = self.device()
        self.maxima['gpu'].write_text('826000000')
        self.cooling['gpu'].write_text('4')
        limits.apply(Range(50))
        self.cooling['gpu'].write_text('0')
        with self.assertRaisesRegex(ValueError, 'gpu already capped'):
            limits.apply(Range(50))
        self.assertFalse(limits.journal.exists())
        self.maxima['gpu'].write_text('1200000000')
        limits.apply(Range(50))
        limits.restore()
        self.assertEqual(self.maxima['gpu'].read_text().strip(), '1200000000')

    def test_masked_equal_and_unrelated_cooling(self):
        limits = self.device()
        fan = self.root / 'class/thermal/cooling_device30'
        fan.mkdir()
        (fan / 'type').write_text('pwm-fan')
        (fan / 'cur_state').write_text('4')
        limits.apply(Range(50))
        self.cooling['gpu'].write_text('4')
        self.cooling['policy0'].write_text('2')
        with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
            limits.restore()
        self.assertEqual(set(limits.owned), {'gpu', 'policy0'})
        self.assertEqual(self.maxima['policy6'].read_text().strip(), '4396800')
        self.cooling['gpu'].write_text('0')
        self.cooling['policy0'].write_text('0')
        self.maxima['policy0'].write_text('787200')
        limits.restore()
        self.assertEqual(self.maxima['policy0'].read_text(), '787200')
        self.assertEqual(self.maxima['gpu'].read_text().strip(), '1200000000')

    def test_floor_does_not_change_gpu_steps_or_write_minimum(self):
        limits = self.device()
        minimum = self.maxima['gpu'].parent / 'min_freq'
        original = limits.state()
        minimum.write_text('646000000')
        self.assertEqual(limits.state(), original)
        limits.apply(Range(0))
        self.assertEqual(self.maxima['gpu'].read_text().strip(), '160000000')
        limits.restore()
        self.assertEqual(minimum.read_text(), '646000000')

    def test_above_normal_maximum_is_restored(self):
        limits = self.device()
        self.maxima['policy6'].write_text('4608000')
        limits.apply(Range(50))
        limits.restore()
        self.assertEqual(self.maxima['policy6'].read_text().strip(), '4608000')

    def test_mask_appears_during_write(self):
        for resetting in (False, True):
            limits, domains = self.delayed('asama')
            if resetting:
                limits.apply(Range(50))
            gpu = domains[-1]
            submit = gpu.submit
            def mask(previous, target):
                submit(previous, target)
                self.cooling['gpu'].write_text('4')
            gpu.submit = mask
            if resetting:
                with self.assertRaises(ValueError):
                    limits.restore()
            else:
                self.assertTrue(limits.apply(Range(50))['domains'][-1]['waiting'])
            self.assertIn('gpu', limits.owned)
            self.assertEqual(limits.recovering, resetting)
            self.cooling['gpu'].write_text('0')
            gpu.submit = submit
            limits.restore()
            self.assertEqual(gpu.current(), 1200000)

    def test_ambiguous_crash_before_submission(self):
        limits, domains = self.delayed()
        def interrupt(*args):
            raise SystemExit
        domains[0].submit = interrupt
        with self.assertRaises(SystemExit):
            limits.apply(Range(50))
        pending = limits.journal.read_text()
        for value in ('2016000', '1113600'):
            self.maxima['policy0'].write_text(value)
            with self.assertRaises(ValueError):
                run(self.root, limits.journal, '--recover')
            self.assertEqual(limits.journal.read_text(), pending)
            self.assertEqual(self.maxima['policy0'].read_text(), value)

    def test_stop_recovery_excludes_service(self):
        limits = self.device()
        limits.apply(Range(50))
        self.cooling['gpu'].write_text('4')
        with self.assertRaises(ValueError):
            run(self.root, limits.journal, '--restore')
        self.assertEqual(list(json.loads(limits.journal.read_text())), ['gpu'])
        self.cooling['gpu'].write_text('0')
        with limits.journal.with_suffix('.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            run(self.root, limits.journal, '--recover')
            self.assertTrue(limits.journal.exists())
        run(self.root, limits.journal, '--recover')
        self.assertFalse(limits.journal.exists())

    def test_restart_serves_state_and_retries_when_cool(self):
        limits = self.device()
        limits.apply(Range(50))
        self.cooling['gpu'].write_text('4')
        ready = multiprocessing.Event()
        child = multiprocessing.Process(target=restart, args=(self.root, limits.journal, ready))
        child.start()
        self.addCleanup(child.join, 5)
        self.addCleanup(child.terminate)
        self.assertTrue(ready.wait(5))
        proxy = dbus.Interface(dbus.SessionBus().get_object(NAME, PATH), NAME)
        self.assertTrue(json.loads(proxy.GetState())['active'])
        with self.assertRaises(dbus.DBusException):
            proxy.Reset()
        self.cooling['gpu'].write_text('0')
        deadline = time.monotonic() + 5
        while limits.journal.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(json.loads(proxy.GetState())['active'])
        self.assertEqual(self.maxima['gpu'].read_text().strip(), '1200000000')

    def test_cpu_publication_lags_cooling_release(self):
        limits, domains = self.delayed('daisen')
        limits.apply(Range(50))
        cpu = domains[0]
        self.cooling['policy0'].write_text('2')
        cpu.maximum.write_text('672000')
        with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
            limits.restore()
        self.cooling['policy0'].write_text('0')
        cpu.pending = 1113600
        cpu.left = 2
        limits.restore()
        self.assertEqual(cpu.current(), 2016000)
        self.assertFalse(limits.journal.exists())
