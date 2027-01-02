#!/usr/bin/env python3
"""What Samsung's sensor configuration and the registry say about this tablet.

    registry.py show FILES                 the revision, and the accelerometer's axes
    registry.py changes BEFORE AFTER       each value that the DSP changed in the copy
    registry.py firmware FILE...           what the DSP's program knows about the light

The configuration has up to four files for one sensor, each for other board
revisions. On Android the DSP picks with ssc_hw_rev: androidboot.revision, which the
bootloader gives to Samsung's kernel only. But the registry in persist is Android's
own result of that choice, so the files that agree with it tell the revision.
"""
import json
from pathlib import Path
import re
import sys

# The last revision in Samsung's device trees for the SM-T860, and the one for its
# SM8150P (sm8150-sec-gts6lwifi-overlay-r06). Only used when the registry allows it.
LAST_REVISION = 6


def load(path):
    """Samsung's JSON has commas too many and commas missing; the DSP takes both."""
    text = re.sub(r'([}\]"])(\s*\n\s*")', r'\1,\2', path.read_text())
    return json.loads(re.sub(r',(\s*[}\]])', r'\1', text))


def groups(path):
    """{'lsm6dso_0_platform.orient': {'x': '-x'}}, from a configuration or an entry."""
    found = {}

    def walk(name, group):
        values = {}
        for key, item in group.items():
            if isinstance(item, dict) and 'data' in item:
                try:
                    values[key] = float(item['data'])
                except ValueError:
                    values[key] = item['data']
            elif isinstance(item, dict):
                walk(name + key, item)
        if values:
            found[name] = values
    for name, group in load(path).items():
        if name != 'config' and isinstance(group, dict):
            walk(name, group)
    return found


def revision(sensors):
    """(the revision or None, why). sensors has config and registry."""
    choices, unread = {}, []
    for path in sorted((sensors / 'config').glob('*.json')):
        try:
            allowed = load(path).get('config', {}).get('revision')
        except ValueError:
            unread.append(f'{path.name}: not JSON')
            continue
        if allowed:
            for name, values in groups(path).items():
                choices.setdefault(name, []).append((values, {int(number) for number in allowed}))
    possible, why = None, unread
    for name, files in sorted(choices.items()):
        if all(values == files[0][0] for values, _ in files):
            continue
        entry = sensors / 'registry' / name
        have = groups(entry).get(name) if entry.is_file() else None
        fits = set().union(*(numbers for values, numbers in files if values == have))
        if not fits:
            why.append(f'{name}: of no file')
            continue
        why.append(f'{name}: {min(fits)} to {max(fits)}')
        possible = fits if possible is None else possible & fits
    why = '; '.join(why)
    if not possible:
        return None, why or 'no file depends on it'
    return LAST_REVISION if LAST_REVISION in possible else min(possible), why


def show(files):
    number, why = revision(files / 'sensors')
    print(f'revision from the registry: {number} ({why})')
    served = files / 'ssc_core/ssc_hw_rev'
    print('revision for the DSP:', served.read_text().strip() if served.exists() else 'none')
    for name in ('lsm6dso_0_platform.orient', 'ak0991x_0_platform.orient', 'sns_hw_revision'):
        entry = files / 'sensors/registry' / name
        print(name, groups(entry).get(name) if entry.is_file() else 'missing')


def changes(before, after):
    count = 0
    for path in sorted(after.rglob('*')):
        old = before / path.relative_to(after)
        if not path.is_file() or old.is_file() and old.read_bytes() == path.read_bytes():
            continue
        count += 1
        try:
            was, now = groups(old) if old.is_file() else {}, groups(path)
        except (ValueError, AttributeError):
            print(path.name, 'changed, not JSON')
            continue
        lines = [f'  {key}: {was.get(name, {}).get(key)} -> {value}' for name, values in now.items()
                 for key, value in values.items() if was.get(name, {}).get(key) != value]
        print(path.name if old.is_file() else f'{path.name} (new)', *(lines or ['  the same values']), sep='\n')
    print(f'{count} files changed')


def firmware(paths):
    words = set()
    for path in paths:
        words.update(re.findall(rb'[\x20-\x7e]{5,}', path.read_bytes()))
    wanted = re.compile(rb'veml|ssc_core|ssc_hw_rev|ssc_mode|hw_revision|ambient_light|auto_brightness|oemconfig|sensor_vdd', re.I)
    found = sorted(word.decode() for word in words if wanted.search(word))
    print(f'{len(found)} texts in {len(paths)} files')
    for word in found[:150]:
        print(' ', word[:160])


if __name__ == '__main__':
    command, *names = sys.argv[1:]
    paths = [Path(name) for name in names]
    if command == 'firmware':
        firmware(paths)
    else:
        {'show': show, 'changes': changes}[command](*paths)
