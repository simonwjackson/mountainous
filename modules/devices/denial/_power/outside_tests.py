"""Another program rewrites scaling_max_freq, as korri-limitsd does every 30 s."""
import json
import multiprocessing
import time

import dbus

from limits import Limits, Range
from service import NAME, PATH, run


class OutsideTests:
    def korri_reasserts(self):
        # Governor, then maximum, then minimum, with O_TRUNC. asama gives Korri
        # no GPU node, so its GPU ceiling keeps our value.
        for name, top in (('policy0', '3628800'), ('policy6', '4396800')):
            self.maxima[name].write_text(top + '\n')
            minimum = self.maxima[name].parent / 'scaling_min_freq'
            minimum.write_text(minimum.read_text())

    def ceilings(self):
        return {name: path.read_text().strip() for name, path in self.maxima.items()}

    def until(self, check, seconds=5):
        deadline = time.monotonic() + seconds
        while not check() and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertTrue(check())

    def serving(self, limits):
        from test_limits import serve
        ready = multiprocessing.Event()
        child = multiprocessing.Process(target=serve, args=(limits, ready))
        child.start()
        self.addCleanup(child.join, 5)
        self.addCleanup(child.terminate)
        self.assertTrue(ready.wait(5))
        return dbus.Interface(dbus.SessionBus().get_object(NAME, PATH), NAME)

    def test_slider_moves_after_outside_reset(self):
        limits = self.device()
        original = self.ceilings()
        limits.apply(Range(0))
        self.korri_reasserts()
        self.assertEqual(limits.state()['level'], 0)
        state = limits.apply(Range(60))
        self.assertEqual(state['level'], 60)
        self.assertTrue(all(d['current'] < d['baseline'] for d in state['domains']))
        self.korri_reasserts()
        limits.apply(Range(0))
        self.assertEqual(self.ceilings(), {'policy0': '384000', 'policy6': '768000', 'gpu': '160000000'})
        Limits(self.root, limits.journal).restore()
        self.assertEqual(self.ceilings(), original)

    def test_service_holds_level_after_outside_reset(self):
        limits = self.device()
        original = self.ceilings()
        proxy = self.serving(limits)
        proxy.Apply(0, 0, 100, 0, 100)
        held = self.ceilings()
        for _ in range(2):
            self.korri_reasserts()
            self.assertNotEqual(self.ceilings(), held)
            self.until(lambda: self.ceilings() == held)
        self.until(lambda: json.loads(limits.journal.read_text())['policy6'] == [4396800, 768000])
        self.assertEqual(json.loads(proxy.GetState())['level'], 0)
        # After Reset the outside values are nobody's business again.
        proxy.Reset()
        self.korri_reasserts()
        time.sleep(0.3)
        self.assertEqual(self.ceilings(), original)

    def test_reclaim_survives_a_crash(self):
        limits = self.device()
        original = self.ceilings()
        limits.apply(Range(0))
        self.korri_reasserts()
        self.assertEqual(limits.reclaim(), ['policy0', 'policy6'])
        self.assertEqual(limits.reclaim(), [])
        run(self.root, limits.journal, '--recover')
        self.assertEqual(self.ceilings(), original)
        self.assertFalse(limits.journal.exists())

    def test_reclaim_leaves_other_caps_alone(self):
        # Below ours, and between ours and full speed: someone else caps it.
        for value in ('384000', '2000000'):
            limits = self.device()
            limits.apply(Range(25))
            self.maxima['policy0'].write_text(value)
            before = self.contents()
            self.assertEqual(limits.reclaim(), [])
            self.assertEqual(self.contents(), before)

    def test_other_cap_releases_the_rest_instead_of_sticking(self):
        for value in ('384000', '2000000'):
            limits = self.device()
            limits.apply(Range(25))
            self.maxima['policy0'].write_text(value)
            with self.assertRaisesRegex(ValueError, 'policy0 already capped'):
                limits.apply(Range(50))
            self.assertEqual(self.ceilings(), {'policy0': value, 'policy6': '4396800', 'gpu': '1200000000'})
            self.assertFalse(limits.state()['active'])
            self.maxima['policy0'].write_text('3628800')
            self.assertEqual(limits.apply(Range(50))['level'], 50)

    def test_missing_policy_does_not_strand_the_gpu(self):
        limits = self.device()
        limits.apply(Range(0))
        policy = self.maxima['policy6'].parent
        policy.rename(self.root / 'offline')
        with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
            limits.apply(Range(50))
        self.assertEqual(self.maxima['gpu'].read_text().strip(), '1200000000')
        (self.root / 'offline').rename(policy)
        limits.restore()
        self.assertEqual(limits.apply(Range(50))['level'], 50)

    def test_cooling_blocks_only_its_own_domain(self):
        limits = self.device()
        limits.apply(Range(0))
        self.korri_reasserts()
        self.cooling['policy0'].write_text('3')
        self.maxima['policy0'].write_text('2400000')
        self.cooling['gpu'].write_text('3')
        self.assertEqual(limits.reclaim(), ['policy6'])
        self.assertIn('policy0', limits.waiting)
        self.assertEqual(self.ceilings(), {'policy0': '2400000', 'policy6': '768000', 'gpu': '160000000'})
        self.assertFalse(limits.recovering)
        self.cooling['policy0'].write_text('0')
        self.maxima['policy0'].write_text('3628800')
        self.assertEqual(limits.reclaim(), ['policy0'])

    def test_service_holds_again_when_cool(self):
        limits = self.device()
        proxy = self.serving(limits)
        proxy.Apply(0, 0, 100, 0, 100)
        held = self.ceilings()
        self.cooling['policy0'].write_text('3')
        self.korri_reasserts()
        self.until(lambda: self.maxima['policy6'].read_text().strip() == '768000')
        self.assertEqual(self.maxima['policy0'].read_text().strip(), '3628800')
        # Thermal releases without a write that anyone could watch.
        self.cooling['policy0'].write_text('0')
        self.until(lambda: self.ceilings() == held)

    def test_outside_reset_during_apply_keeps_the_old_level(self):
        for first in (True, False):
            limits = self.device()
            original = self.ceilings()
            domains = list(limits.domains(self.root))
            limits.domains = lambda root: domains
            if not first:
                limits.apply(Range(50))
            held = self.ceilings()
            gpu = domains[-1]
            submit = gpu.submit
            def interrupted(previous, target):
                submit(previous, target)
                self.korri_reasserts()
                gpu.submit = submit
            gpu.submit = interrupted
            with self.assertRaisesRegex(ValueError, 'Limits changed during apply'):
                limits.apply(Range(0))
            self.assertFalse(limits.recovering)
            limits.reclaim()
            self.assertEqual(self.ceilings(), held)
            self.assertEqual(limits.state()['active'], not first)
            limits.restore()
            self.assertEqual(self.ceilings(), original)

    def test_unsettled_reclaim_is_recovered(self):
        limits, domains = self.delayed('asama')
        original = self.ceilings()
        limits.apply(Range(0))
        self.maxima['policy0'].write_text('3628800\n')
        limits.settle_seconds = 0
        domains[0].delay = 100
        with self.assertRaises(TimeoutError):
            limits.reclaim()
        self.assertTrue(limits.recovering)
        domains[0].left = 0
        for d in domains:
            d.delay = 0
        limits.settle_seconds = 1
        limits.restore()
        self.assertEqual(self.ceilings(), original)
