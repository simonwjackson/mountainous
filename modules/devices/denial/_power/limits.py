"""Power1: all public frequencies are kHz. current is the effective ceiling,
not an instantaneous clock. steps contains normal clocks only. Apply takes
percentages of each domain's usable span. When no step is inside the personal
bounds, current shows the nearest allowed step (ties go to the lower clock).
"""

import json
import re
from dataclasses import dataclass
from pathlib import Path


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

    def steps(self, baseline):
        floor = self.khz(self.minimum.read_text())
        values = {self.khz(v) for v in self.available.read_text().split()}
        steps = sorted(v for v in values if floor <= v <= baseline)
        if not steps:
            raise ValueError(f'No usable clocks for {self.id}')
        return steps

    def write(self, previous, target):
        if target < self.khz(self.minimum.read_text()) or self.current() != previous:
            raise ValueError(f'{self.id} limits changed externally')
        self.maximum.write_text(f'{target * self.scale}\n')
        if self.current() != target:
            raise ValueError(f'{self.id} did not accept its ceiling')


def discover(root):
    cpu = root / 'devices/system/cpu/cpufreq'
    domains = [Domain(p) for p in sorted(cpu.iterdir()) if re.fullmatch(r'policy[0-9]+', p.name)]
    if not domains:
        raise ValueError('No CPU policies')
    domains.append(Domain(root / 'class/devfreq/3d00000.gpu', gpu=True))
    return domains


class Limits:
    def __init__(self, root: Path, journal: Path):
        self.root = root
        self.journal = journal
        self.settings = Range()
        self.owned = json.loads(journal.read_text()) if journal.exists() else {}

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
        for domain in discover(self.root):
            current = domain.current()
            baseline = self.owned.get(domain.id, [current])[0]
            info = dict(id=domain.id, baseline=baseline, current=current,
                        steps=domain.steps(baseline))
            if domain.id != 'gpu':
                info['cpus'] = domain.cpus()
            yield domain, info

    def state(self):
        return dict(**vars(self.settings), active=bool(self.owned),
                    domains=[info for _, info in self.snapshot()])

    def apply(self, settings):
        before = self.owned
        plan = list(self.snapshot())
        if before and set(before) != {d.id for d, _ in plan}:
            raise ValueError('Device policies changed; reset first')
        pending = {}
        for d, info in plan:
            old = info['current']
            if before and before[d.id][1:] != [old]:
                raise ValueError(f'{d.id} changed; reset first')
            target = settings.target(d.id, info['steps'])
            pending[d.id] = [info['baseline'], old, target]
        self.save(pending)
        attempted = []
        try:
            for d, _ in plan:
                _, old, target = pending[d.id]
                if target != old:
                    attempted.append(d)
                    d.write(old, target)
            self.save({key: [base, new] for key, (base, _, new) in pending.items()})
        except (OSError, ValueError):
            failed = []
            for d in reversed(attempted):
                _, old, target = pending[d.id]
                try:
                    if d.current() != old:
                        d.write(target, old)
                except (OSError, ValueError):
                    failed.append(d.id)
            if failed:
                raise ValueError(f'Rollback incomplete: {failed}; reset required')
            self.save(before)
            raise
        self.settings = settings
        return self.state()

    def restore(self):
        if not self.owned:
            return
        remaining = self.owned.copy()
        for d in discover(self.root):
            if d.id not in remaining:
                continue
            baseline, *expected = remaining[d.id]
            try:
                current = d.current()
                # Never overwrite a ceiling someone else set after our write.
                if current != baseline and current in expected:
                    d.write(current, baseline)
                del remaining[d.id]
            except (OSError, ValueError):
                continue
        self.save(remaining)
        if remaining:
            raise ValueError(f'Restore incomplete: {list(remaining)}')
        self.settings = Range()
