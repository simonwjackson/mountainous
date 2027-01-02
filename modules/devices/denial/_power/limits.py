"""Power1: all public frequencies are kHz. current is the effective ceiling,
not an instantaneous clock. steps contains normal clocks only. Apply takes
percentages of each domain's usable span. When no step is inside the personal
bounds, current shows the nearest allowed step (ties go to the lower clock).
"""

import json
import re
import time
from dataclasses import dataclass
from pathlib import Path

from cooling import cooling, guard


@dataclass(frozen=True)
class Range:
    level: int = 100
    cpuLow: int = 0
    cpuHigh: int = 100
    gpuLow: int = 0
    gpuHigh: int = 100

    def __post_init__(self):
        if not (0 <= self.level <= 100 and 0 <= self.cpuLow <= self.cpuHigh <= 100
                and 0 <= self.gpuLow <= self.gpuHigh <= 100):
            raise ValueError('Expected ordered percentages from 0 to 100')

    def target(self, name, steps):
        low, high = ((self.gpuLow, self.gpuHigh) if name == 'gpu'
                     else (self.cpuLow, self.cpuHigh))
        span = steps[-1] - steps[0]
        inside = [s for s in steps if low * span <= (s - steps[0]) * 100 <= high * span]
        offset = span * (100 * low + self.level * (high - low))
        return min(inside or steps, key=lambda s: abs((s - steps[0]) * 10000 - offset))


class Domain:
    def __init__(self, path, gpu=False):
        self.id = 'gpu' if gpu else path.name
        self.scale = 1000 if gpu else 1
        prefix = '' if gpu else 'scaling_'
        self.maximum = path / (prefix + 'max_freq')
        self.minimum = path / (prefix + 'min_freq')
        self.available = path / (prefix + 'available_frequencies')

    def cpus(self):
        try:
            ids = (self.maximum.parent / 'related_cpus').read_text().split()
            return sorted(map(int, ids))
        except (OSError, ValueError):
            return []

    def khz(self, raw):
        value, remainder = divmod(int(raw), self.scale)
        if remainder or value <= 0:
            raise ValueError(f'Invalid frequency for {self.id}')
        return value

    def current(self):
        return self.khz(self.maximum.read_text())

    def normal(self):
        # scaling_available_frequencies excludes boost. Denial raises GPU
        # min_freq transiently; devfreq clamps that hint to the chosen max.
        return {self.khz(v) for v in self.available.read_text().split()}

    def floor(self):
        return 0 if self.id == 'gpu' else self.khz(self.minimum.read_text())

    def steps(self, baseline):
        floor = self.floor()
        values = self.normal()
        steps = sorted(v for v in values if floor <= v <= baseline)
        if not steps:
            raise ValueError(f'No usable clocks for {self.id}')
        return steps

    def submit(self, previous, target):
        if target < self.floor() or self.current() != previous:
            raise ValueError(f'{self.id} limits changed externally')
        self.maximum.write_text(f'{target * self.scale}\n')

    def settle(self, previous, target, deadline):
        # cpufreq may still publish the previous ceiling after a successful
        # write. Only that value is stale; never chase an unrelated limit.
        while True:
            current = self.current()
            if current == target:
                return
            if current != previous:
                raise ValueError(f'{self.id} changed externally to {current}')
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError(f'{self.id} still at {previous}, waiting for {target}')
            time.sleep(min(0.01, left))


def discover(root):
    cpu = root / 'devices/system/cpu/cpufreq'
    domains = [Domain(p) for p in sorted(cpu.iterdir()) if re.fullmatch(r'policy[0-9]+', p.name)]
    if not domains:
        raise ValueError('No CPU policies')
    domains.append(Domain(root / 'class/devfreq/3d00000.gpu', gpu=True))
    return domains


class Limits:
    # One budget per pass, not per policy. Normal writes need no sleep.
    settle_seconds = 1.0

    def __init__(self, root: Path, journal: Path, domains=discover):
        self.domains = domains
        self.root = root
        self.journal = journal
        self.settings = Range()
        self.learned = {}
        self.chosen = False
        self.waiting = set()
        self.uncertain = set()
        self.submitted = set()
        self.owned = json.loads(journal.read_text()) if journal.exists() else {}
        self.recovering = bool(self.owned)

    def save(self, entries):
        # Record both possible values before touching sysfs, even for rollback.
        if entries:
            tmp = self.journal.with_suffix('.tmp')
            tmp.write_text(json.dumps(entries))
            tmp.replace(self.journal)
        else:
            self.journal.unlink(missing_ok=True)
        self.owned = entries

    def remember(self, domain, current, warm):
        # A cool full-speed reading is evidence, not ownership. Never persist
        # it: we cannot observe writes while the service is stopped.
        name = domain.id
        if not warm and current >= max(domain.normal()):
            self.learned[name] = current
        elif not warm or current > self.learned.get(name, current):
            self.learned.pop(name, None)

    def learn(self):
        """Sample only unknown idle domains. Return whether to try again."""
        unknown = False
        for d in self.domains(self.root):
            if d.id in self.owned or d.id in self.learned:
                continue
            if not cooling(self.root, d):
                self.remember(d, d.current(), False)
            unknown |= d.id not in self.learned
        return unknown

    def snapshot(self):
        for domain in self.domains(self.root):
            warm = cooling(self.root, domain)
            current = domain.current()
            entry = self.owned.get(domain.id)
            if not entry:
                self.remember(domain, current, warm)
            # A masked maximum says nothing about the baseline. Use the
            # highest normal clock for display only until we can acquire it.
            if warm:
                baseline = entry[0] if entry else self.learned.get(domain.id, max(domain.normal()))
            elif not entry or self.displaced(domain, current):
                baseline = current
            else:
                baseline = entry[0]
            info = dict(id=domain.id, baseline=baseline, current=current,
                        steps=domain.steps(baseline), waiting=domain.id in self.waiting)
            if domain.id != 'gpu':
                info['cpus'] = domain.cpus()
            yield domain, info, warm

    def displaced(self, domain, current, warm=False):
        # sysfs holds one maximum request per domain, and the lowest request
        # wins. A ceiling above ours therefore proves that another program
        # replaced our request. When cool, only reclaim a full-speed rewrite.
        # While warm, a lower visible ceiling may be cooling alone. Reclaim
        # only by lowering below it, never by raising to the chosen target.
        entry = self.owned.get(domain.id, ())
        return (len(entry) in (2, 3) and current > entry[-1]
                and (warm or current >= max(domain.normal())))

    def state(self):
        return dict(**vars(self.settings), active=self.chosen or bool(self.owned),
                    domains=[info for _, info, _ in self.snapshot()])

    def write(self, domain, baseline, previous, target, deadline, *, lower=False):
        # Two values mean confirmed; a third records an in-flight target.
        prior = self.owned
        if not lower:
            guard(self.root, domain)
        # Never use a transient cooling cap as the previous user request.
        old = previous
        if lower:
            old = prior[domain.id][1] if domain.id in prior else baseline
        pending = [baseline, old, target]
        self.save({**prior, domain.id: [*pending, 'intent']})
        try:
            if not lower:
                guard(self.root, domain)
            domain.submit(previous, target)
        except (OSError, ValueError):
            self.save(prior)
            raise
        self.learned.pop(domain.id, None)
        self.submitted.add(domain.id)
        self.save({**prior, domain.id: pending})
        domain.settle(previous, target, deadline)
        if not lower:
            guard(self.root, domain)
        self.save({**prior, domain.id: [baseline, target]})

    def plan(self, settings, observed, applying):
        work, waiting = [], set()
        for name in observed:
            self.learned.pop(name, None)
        snapshot = list(self.snapshot())
        if applying and self.owned.keys() - {d.id for d, _, _ in snapshot}:
            self.restore()
            raise ValueError('Missing policy')
        for d, info, warm in snapshot:
            name, current = d.id, info['current']
            entry = self.owned.get(name)
            target = settings.target(name, info['steps'])
            if warm:
                # A write event can be our own. Only discount it when our
                # submission also reads back. Otherwise wait for unmasking.
                if self.displaced(d, current, warm=True):
                    self.uncertain.discard(name)
                elif entry and name in observed and (name not in self.submitted or current != entry[-1]):
                    self.uncertain.add(name)
                if not entry and name in self.learned and target < current:
                    work.append((d, info, warm, target))
                    continue
                if not entry or len(entry) != 2 or name in self.uncertain:
                    waiting.add(name)
                    continue
                if current == target == entry[1]:
                    continue
                if target >= current:
                    waiting.add(name)
                    continue
            else:
                self.uncertain.discard(name)
                if entry and len(entry) == 3 and current == entry[-1]:
                    entry = [entry[0], current]
                    self.save({**self.owned, name: entry})
                if entry and len(entry) == 3 and current == entry[1]:
                    # A submitted write may still be publishing, or Korri
                    # may already have restored full speed while masked.
                    try:
                        d.settle(current, entry[-1], time.monotonic() + self.settle_seconds)
                    except TimeoutError:
                        if not self.displaced(d, current):
                            waiting.add(name)
                            continue
                    else:
                        waiting.add(name)
                        continue
                if (info['baseline'] < max(d.normal()) or
                        (entry and current != entry[-1] and not self.displaced(d, current))):
                    if applying:
                        self.restore()
                        raise ValueError(f'{name} already capped; refusing ownership')
                    # A release can precede publication. Never write through
                    # an unexplained cap; retry only already deferred domains.
                    if name in self.waiting:
                        waiting.add(name)
                    continue
            work.append((d, info, warm, target))
        return work, waiting

    def reconcile(self, settings, observed=(), *, applying=False):
        work, waiting = self.plan(settings, observed, applying)
        self.submitted.difference_update(observed)
        before = self.owned
        deadline = time.monotonic() + self.settle_seconds
        reclaimed = []
        attempted = []
        try:
            for d, info, warm, target in work:
                current = info['current']
                if current == target:
                    continue
                displaced = self.displaced(d, current, warm)
                attempted.append((d, info))
                try:
                    self.write(d, info['baseline'], current, target, deadline, lower=warm)
                except (ValueError, TimeoutError):
                    if not cooling(self.root, d):
                        raise
                    waiting.add(d.id)
                    continue
                if displaced:
                    reclaimed.append(d.id)
            confirmed = self.owned.copy()
            for d, info, warm, target in work:
                if d.id in waiting:
                    continue
                if d.current() != target:
                    if not cooling(self.root, d):
                        raise ValueError('Limits changed during apply')
                    waiting.add(d.id)
                elif info['current'] == target:
                    if cooling(self.root, d):
                        waiting.add(d.id)
                    else:
                        confirmed[d.id] = [info['baseline'], target]
            if confirmed != self.owned:
                self.save(confirmed)
                for name in confirmed:
                    self.learned.pop(name, None)
        except (OSError, ValueError):
            if not applying and any(len(self.owned.get(d.id, ())) > 2 for d, _ in attempted):
                self.recovering = True
            else:
                self.rollback(attempted, before)
            raise
        self.waiting = waiting
        return reclaimed

    def apply(self, settings, observed=()):
        if self.recovering:
            raise ValueError('Reset pending')
        self.reconcile(settings, observed, applying=True)
        self.settings = settings
        self.chosen = True
        return self.state()

    def reclaim(self, observed=()):
        if self.recovering or not self.chosen:
            for name in observed:
                self.learned.pop(name, None)
            return []
        return self.reconcile(self.settings, observed)

    def rollback(self, plan, before):
        deadline = time.monotonic() + self.settle_seconds
        failed = []
        reverted = before.copy()
        for d, info in reversed(plan):
            entry = self.owned.get(d.id)
            if entry == before.get(d.id):
                continue
            try:
                if self.chosen and len(entry) in (2, 3) and cooling(self.root, d):
                    # Raising a masked request is unsafe. Keep its journal
                    # and resume the old choice when it becomes visible.
                    reverted[d.id] = entry
                    self.waiting.add(d.id)
                    continue
                guard(self.root, d)
                if len(entry) not in (2, 3):
                    raise ValueError('Ambiguous write')
                if len(entry) == 3:
                    d.settle(*entry[1:], deadline)
                if self.displaced(d, d.current()):
                    # Our write is already gone. reclaim restores the old level.
                    continue
                previous = before.get(d.id, [None, info['baseline']])[1]
                self.write(d, entry[0], entry[-1], previous, deadline)
            except (OSError, ValueError):
                failed.append(d.id)
        if failed:
            self.recovering = True
            raise ValueError(f'Rollback incomplete: {failed}; reset required')
        self.save(reverted)

    def restore(self):
        self.chosen = False
        self.waiting.clear()
        self.uncertain.clear()
        self.submitted.clear()
        self.settings = Range()
        self.recovering = bool(self.owned)
        if not self.owned:
            return
        deadline = time.monotonic() + self.settle_seconds
        for d in self.domains(self.root):
            if d.id not in self.owned:
                continue
            entry = self.owned[d.id]
            baseline, expected = entry[0], entry[-1]
            try:
                if len(entry) not in (2, 3) or baseline < max(d.normal()):
                    continue
                guard(self.root, d)
                current = d.current()
                if len(entry) == 3 and current == entry[1]:
                    # A stale baseline is not evidence that rollback succeeded.
                    d.settle(entry[1], expected, deadline)
                    current = d.current()
                elif current < expected:
                    # cpufreq publishes a cooling release asynchronously too.
                    # Give it the same bounded readback window. An unrelated
                    # lower limit that persists must never be raised by us.
                    while current < expected and time.monotonic() < deadline:
                        time.sleep(0.01)
                        current = d.current()
                    guard(self.root, d)
                # Reset only restores from our own unmasked readback. Leave
                # any other visible cap alone. A warm reclaim replaces the
                # single sysfs request: if a writer other than Korri set an
                # intermediate cap hidden by cooling, we cannot recover it.
                # Restore the trusted baseline, not the transient cooling cap.
                if current == expected and current != baseline:
                    self.write(d, baseline, current, baseline, deadline)
                guard(self.root, d)
                self.save({key: value for key, value in self.owned.items() if key != d.id})
                self.remember(d, d.current(), cooling(self.root, d))
            except (OSError, ValueError):
                continue
        if self.owned:
            raise ValueError(f'Restore incomplete: {list(self.owned)}')
        self.settings = Range()
        self.recovering = False
