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

from cooling import guard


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

    def snapshot(self):
        for domain in self.domains(self.root):
            current = domain.current()
            baseline = self.owned.get(domain.id, [current])[0]
            if self.displaced(domain, current):
                baseline = current
            info = dict(id=domain.id, baseline=baseline, current=current,
                        steps=domain.steps(baseline))
            if domain.id != 'gpu':
                info['cpus'] = domain.cpus()
            yield domain, info

    def displaced(self, domain, current):
        # sysfs holds one maximum request per domain, and the lowest request
        # wins. A ceiling above ours therefore proves that another program
        # replaced our request. At or above every normal clock it caps nothing,
        # so lowering it again overrides nobody. Any other value may be a cap.
        entry = self.owned.get(domain.id, ())
        return (len(entry) == 2 and current > entry[1]
                and current >= max(domain.normal()))

    def foreign(self, plan):
        if self.owned and set(self.owned) != {d.id for d, _ in plan}:
            return True
        return any(self.owned[d.id][1:] != [info['current']]
                   and not self.displaced(d, info['current'])
                   for d, info in plan if self.owned)

    def state(self):
        return dict(**vars(self.settings), active=bool(self.owned),
                    domains=[info for _, info in self.snapshot()])

    def write(self, domain, baseline, previous, target, deadline):
        # Two values mean confirmed; a third records an in-flight target.
        # Journal only this attempt, never a later unissued write in the plan.
        prior = self.owned
        guard(self.root, domain)
        # A crash between journal and syscall leaves ambiguous ownership.
        # Do not infer submission even if a different writer hits the target.
        self.save({**prior, domain.id: [baseline, previous, target, 'intent']})
        try:
            guard(self.root, domain)
            domain.submit(previous, target)
        except (OSError, ValueError):
            self.save(prior)
            raise
        self.save({**prior, domain.id: [baseline, previous, target]})
        domain.settle(previous, target, deadline)
        guard(self.root, domain)
        self.save({**prior, domain.id: [baseline, target]})

    def apply(self, settings):
        if self.recovering:
            raise ValueError('Reset pending')
        plan = list(self.snapshot())
        for d, _ in plan:
            guard(self.root, d)
        if self.foreign(plan):
            # Do what Reset does, so no other domain stays low behind a slider
            # that cannot move. Then acquire afresh, or refuse the foreign cap.
            self.restore()
            plan = list(self.snapshot())
        before = self.owned
        targets = {}
        for d, info in plan:
            guard(self.root, d)
            if info['baseline'] < max(d.normal()):
                raise ValueError(f'{d.id} already capped; refusing ownership')
            targets[d.id] = settings.target(d.id, info['steps'])
        deadline = time.monotonic() + self.settle_seconds
        try:
            for d, info in plan:
                if targets[d.id] != info['current']:
                    self.write(d, info['baseline'], info['current'], targets[d.id], deadline)
            confirmed = {d.id: [info['baseline'], targets[d.id]] for d, info in plan}
            for d, _ in plan:
                guard(self.root, d)
                if d.current() != targets[d.id]:
                    raise ValueError('Limits changed during apply')
            self.save(confirmed)
        except (OSError, ValueError):
            self.rollback(plan, before)
            raise
        self.settings = settings
        return self.state()

    def reclaim(self):
        """Lower again what another program raised to full speed.

        Return the reclaimed ids. Raise when a domain must be tried again.
        """
        if self.recovering or not self.owned:
            return []
        deadline = time.monotonic() + self.settle_seconds
        reclaimed, failure = [], None
        for d in self.domains(self.root):
            entry = self.owned.get(d.id)
            try:
                current = d.current()
                if entry is None or entry[1:] == [current]:
                    continue
                # Cooling hides whether our request still holds. Ask again later.
                guard(self.root, d)
                if self.displaced(d, current):
                    self.write(d, current, current, entry[1], deadline)
                    reclaimed.append(d.id)
            except (OSError, ValueError) as error:
                failure = failure or error
                if d.id in self.owned and len(self.owned[d.id]) != 2:
                    # The write may still land. Only recovery may decide.
                    self.recovering = True
                    break
        if failure:
            raise failure
        return reclaimed

    def rollback(self, plan, before):
        deadline = time.monotonic() + self.settle_seconds
        failed = []
        for d, info in reversed(plan):
            entry = self.owned.get(d.id)
            if entry == before.get(d.id):
                continue
            try:
                guard(self.root, d)
                if len(entry) not in (2, 3):
                    raise ValueError('Ambiguous write')
                if len(entry) == 3:
                    d.settle(*entry[1:], deadline)
                if self.displaced(d, d.current()):
                    # Our write is already gone. reclaim restores the old level.
                    continue
                self.write(d, entry[0], entry[-1], info['current'], deadline)
            except (OSError, ValueError):
                failed.append(d.id)
        if failed:
            self.recovering = True
            raise ValueError(f'Rollback incomplete: {failed}; reset required')
        self.save(before)

    def restore(self):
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
                # A third-party ceiling is not ours to undo.
                if current == expected and current != baseline:
                    self.write(d, baseline, current, baseline, deadline)
                guard(self.root, d)
                self.save({key: value for key, value in self.owned.items() if key != d.id})
            except (OSError, ValueError):
                continue
        if self.owned:
            raise ValueError(f'Restore incomplete: {list(self.owned)}')
        self.settings = Range()
        self.recovering = False
