import json

from limits import Domain, Limits, Range, discover


class Requests(Domain):
    """The sysfs file stores the user request; reads expose aggregate QoS."""
    def __init__(self, domain, cap):
        super().__init__(domain.maximum.parent, domain.id == 'gpu')
        self.cap = cap

    def current(self):
        return min(super().current(), int(self.cap.read_text()) or max(self.normal()))

    def user(self):
        return super().current()


class Policies(list):
    def __call__(self, root):
        return self


class WaitingTests:
    def requests(self):
        limits = self.device()
        domains = [Requests(d, self.cooling[d.id]) for d in discover(self.root)]
        limits.domains = Policies(domains)
        return limits, domains[0], domains[-1]

    def test_first_lower_needs_baseline_and_only_gpu_waits(self):
        limits, cpu, gpu = self.requests()
        gpu.cap.write_text('826000')
        state = limits.apply(Range(0))
        self.assertEqual(cpu.user(), 384000)
        self.assertEqual(gpu.user(), 1200000)
        self.assertEqual(state['domains'][-1]['baseline'], 1200000)
        self.assertEqual(state['domains'][-1]['steps'][-1], 1200000)
        self.assertEqual(state['domains'][-1]['current'], 826000)
        self.assertEqual(limits.waiting, {'gpu'})
        gpu.cap.write_text('0')
        limits.reclaim()
        self.assertEqual(gpu.user(), 160000)
        self.assertFalse(limits.waiting)

    def test_lower_now_then_raise_in_stages(self):
        limits, cpu, gpu = self.requests()
        limits.apply(Range(100))
        gpu.cap.write_text('826000')
        limits.apply(Range(25))
        low = gpu.user()
        self.assertLess(low, 826000)
        self.assertFalse(limits.waiting)
        limits.apply(Range(100))
        choice = Range(50, 10, 90, 20, 80)
        limits.apply(choice)
        for cap in ('342000', '967000'):
            gpu.cap.write_text(cap)
            limits.reclaim()
            self.assertEqual(gpu.user(), low)
            self.assertEqual(limits.waiting, {'gpu'})
        gpu.cap.write_text('0')
        limits.reclaim()
        self.assertEqual(gpu.user(), choice.target('gpu', sorted(gpu.normal())))
        self.assertFalse(limits.waiting)

    def test_rewrite_hidden_even_at_equal_ceiling(self):
        limits, cpu, gpu = self.requests()
        limits.apply(Range(50))
        limits.reclaim({d.id for d in limits.domains(self.root)})
        cpu.cap.write_text(str(cpu.user()))
        self.korri_reasserts()
        limits.reclaim({'policy0', 'policy6'})
        self.assertIn('policy0', limits.waiting)
        limits.apply(Range(0))
        self.assertEqual(cpu.user(), 3628800)
        cpu.cap.write_text('0')
        limits.reclaim()
        self.assertEqual(cpu.user(), 384000)

    def test_bus_polls_only_latest_choice(self):
        limits, cpu, gpu = self.requests()
        for cap in self.cooling.values():
            cap.write_text('500000')
        proxy = self.serving(limits)
        proxy.Apply(0, 0, 100, 0, 100)
        choice = Range(75, 5, 90, 10, 80)
        reply = json.loads(proxy.Apply(*vars(choice).values()))
        self.assertTrue(reply['active'])
        self.assertFalse(limits.journal.exists())
        self.assertEqual(reply, json.loads(proxy.GetState()))
        for key, value in vars(choice).items():
            self.assertEqual(reply[key], value)
        gpu.cap.write_text('0')
        self.until(lambda: gpu.user() == choice.target('gpu', sorted(gpu.normal())))
        self.assertTrue(json.loads(proxy.GetState())['domains'][0]['waiting'])
        proxy.Reset()
        cpu.cap.write_text('0')
        self.assertFalse(json.loads(proxy.GetState())['active'])
        self.assertEqual(cpu.user(), 3628800)

    def test_reset_or_restart_forgets_waiting_choice(self):
        for restart in (False, True):
            limits, cpu, gpu = self.requests()
            limits.apply(Range(25))
            gpu.cap.write_text('222000')
            limits.apply(Range(75))
            self.assertIn('gpu', limits.waiting)
            if restart:
                limits = Limits(self.root, limits.journal, limits.domains)
            with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
                limits.restore()
            self.assertFalse(limits.waiting)
            self.assertEqual(limits.settings, Range())
            gpu.cap.write_text('0')
            limits.restore()
            limits.reclaim()
            self.assertEqual(gpu.user(), 1200000)
            self.assertFalse(limits.journal.exists())

    def test_cooling_outruns_write(self):
        limits, cpu, gpu = self.requests()
        submit = gpu.submit
        def mask(previous, target):
            submit(previous, target)
            gpu.cap.write_text('222000')
        gpu.submit = mask
        limits.apply(Range(50))
        self.assertEqual(limits.waiting, {'gpu'})
        self.assertEqual(len(limits.owned['gpu']), 3)
        del gpu.submit
        gpu.cap.write_text('0')
        limits.reclaim()
        self.assertFalse(limits.waiting)
        limits.restore()
        self.assertEqual(gpu.user(), 1200000)

    def test_failure_keeps_prior_choice_after_a_warm_lower(self):
        limits, cpu, gpu = self.requests()
        limits.apply(Range(75))
        original = cpu.user()
        cpu.cap.write_text('1900800')
        gpu.maximum.chmod(0o444)
        with self.assertRaises(PermissionError):
            limits.apply(Range(0))
        self.assertEqual(limits.settings.level, 75)
        self.assertEqual(limits.waiting, {'policy0'})
        cpu.cap.write_text('0')
        limits.reclaim()
        self.assertEqual(cpu.user(), original)
        self.assertFalse(limits.recovering)

    def test_warm_lower_survives_korri_before_cooling_releases(self):
        limits, cpu, gpu = self.requests()
        limits.apply(Range(100))
        cpu.cap.write_text('1900800')
        limits.apply(Range(0))
        self.assertEqual(cpu.user(), 384000)
        self.korri_reasserts()
        self.assertEqual(cpu.current(), 1900800)
        limits.reclaim({'policy0', 'policy6'})
        self.assertEqual(cpu.user(), 384000)
        self.assertFalse(limits.waiting)

    def test_reset_after_warm_reclaim_respects_a_visible_foreign_request(self):
        for later in (None, 787200):
            limits, cpu, gpu = self.requests()
            limits.apply(Range(0))
            cpu.cap.write_text('1900800')
            self.korri_reasserts()
            limits.reclaim({'policy0', 'policy6'})
            self.assertEqual(cpu.user(), 384000)
            if later:
                cpu.maximum.write_text(str(later))
            with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
                limits.restore()
            cpu.cap.write_text('0')
            limits.restore()
            self.assertEqual(cpu.user(), later or 3628800)

    def test_ambiguous_rewrite_becomes_proven_during_partial_release(self):
        limits, cpu, gpu = self.requests()
        limits.apply(Range(50))
        held = cpu.user()
        limits.reclaim({'policy0'})
        cpu.cap.write_text('787200')
        self.korri_reasserts()
        limits.reclaim({'policy0', 'policy6'})
        self.assertEqual(cpu.user(), 3628800)
        self.assertEqual(limits.waiting, {'policy0'})
        cpu.cap.write_text('2496000')
        self.assertEqual(limits.reclaim(), ['policy0'])
        self.assertEqual(cpu.user(), held)
        self.assertFalse(limits.waiting)
