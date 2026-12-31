"""Delayed publication on regular files with deterministic read counts."""
from limits import Domain, Limits, Range, discover


class DelayedDomain(Domain):
    def __init__(self, domain):
        super().__init__(domain.maximum.parent, domain.id == 'gpu')
        self.delay = 2
        self.pending = None
        self.writes = []

    def submit(self, previous, target):
        if self.current() != previous:
            raise ValueError('unexpected overwrite')
        self.writes.append(target)
        self.pending = target
        self.left = self.delay

    def current(self):
        if self.pending is not None:
            if self.left == 0:
                self.maximum.write_text(f"{self.pending * self.scale}\n")
                self.pending = None
            else:
                self.left -= 1
        return super().current()


class DelayedTests:
    def delayed(self, host='daisen'):
        limits = self.device(host)
        domains = [DelayedDomain(d) for d in discover(self.root)]
        limits.domains = lambda root: domains
        return limits, domains

    def test_delayed_apply_reset(self):
        for host in ('asama', 'daisen'):
            limits, domains = self.delayed(host)
            original = self.contents()
            state = limits.apply(Range(50))
            if host == 'daisen':
                self.assertEqual(state['domains'][0]['current'], 1113600)
            self.assertTrue(all(d['current'] < d['baseline'] for d in state['domains']))
            limits.restore()
            self.assertEqual(self.contents(), original)

    def test_delayed_rollback(self):
        limits, domains = self.delayed()
        limits.apply(Range(75))
        original = self.contents()
        domains[-1].delay = 0
        domains[-1].submit = Domain.submit.__get__(domains[-1])
        domains[-1].maximum.chmod(0o444)
        with self.assertRaises(PermissionError):
            limits.apply(Range(50))
        self.assertEqual(self.contents(), original)
        self.assertEqual(limits.settings.level, 75)

    def test_unsettled_apply_survives_reset_and_restart(self):
        limits, domains = self.delayed()
        original = self.contents()
        limits.settle_seconds = 0
        domains[0].delay = 100
        with self.assertRaisesRegex(ValueError, 'Rollback incomplete'):
            limits.apply(Range(50))
        with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
            limits.restore()
        self.assertTrue(limits.journal.exists())
        self.assertEqual(limits.owned, {'policy0': [2016000, 2016000, 1113600]})
        self.assertFalse(any(d.writes for d in domains[1:]))
        domains[0].left = 1
        domains[0].delay = 1
        Limits(self.root, limits.journal, limits.domains).restore()
        self.assertEqual(self.contents(), original)

    def test_delayed_reset_keeps_journal(self):
        limits, domains = self.delayed()
        original = self.contents()
        limits.apply(Range(50))
        limits.settle_seconds = 0
        with self.assertRaisesRegex(ValueError, 'Restore incomplete'):
            limits.restore()
        self.assertTrue(limits.journal.exists())
        limits.settle_seconds = 1
        limits.restore()
        self.assertEqual(self.contents(), original)

    def test_external_ceiling_during_pending_apply(self):
        limits, domains = self.delayed()
        limits.settle_seconds = 0
        domains[0].delay = 100
        with self.assertRaises(ValueError):
            limits.apply(Range(50))
        domains[0].pending = None
        self.maxima['policy0'].write_text('998400')
        limits.restore()
        self.assertEqual(domains[0].writes, [1113600])
        self.assertEqual(domains[0].current(), 998400)
        self.assertFalse(limits.journal.exists())

    def test_pending_rollback_waits_for_old_limit_before_reset(self):
        limits, domains = self.delayed()
        original = self.contents()
        limits.apply(Range(75))
        old = domains[0].current()
        for d in domains:
            d.delay = 0
        limits.settle_seconds = 0
        def refuse(previous, target):
            domains[0].delay = 10
            raise PermissionError('GPU disabled')
        domains[-1].submit = refuse
        with self.assertRaisesRegex(ValueError, 'Rollback incomplete'):
            limits.apply(Range(50))
        self.assertEqual(limits.owned['policy0'], [2016000, 1113600, old])
        domains[0].left = 1
        domains[0].delay = 1
        del domains[-1].submit
        limits.settle_seconds = 1
        limits.restore()
        self.assertEqual(self.contents(), original)
