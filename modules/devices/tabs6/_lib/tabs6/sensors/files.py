#!/usr/bin/env python3
"""Copy what the sensor DSP reads to DIR/files, for hexagonrpcd.

    unshare --mount --propagation private files.py SHARED DIR [GROUP]

TABS6_REVISION: the board's revision for the DSP. Without it, the one that Android's
registry shows (registry.py); "none" serves none. TABS6_OEMCONFIG=1 also looks for
the library oemconfig.so, which the DSP asks for, and serves it.

SHARED is ../../../../_dsp-sensors/sensor-files.py, the Tab S9 Ultra's script: the
copies and the check of the registry come from there. The sources are

    vendor    etc/sensors/config, etc/sensors/sns_reg_config
    persist   sensors/registry: the registry with this tablet's calibration

Each partition is mounted only through a read-only loop device, without its
journal. So neither this script nor the kernel can write to it. The copy belongs
to root, and GROUP (hexagonrpcd) can only read it: on this tablet the sensors work
when the DSP may not write its registry.
"""
import contextlib
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys

PARTITIONS = Path(os.environ.get('TABS6_PARTITIONS', '/dev/disk/by-partlabel'))
# The SM-T860 as Samsung's device tree names it: board-id 0x10008 (MTP 1.0), SM8150P.
SOCINFO = {'hw_platform': 'MTP', 'platform_subtype': '0', 'platform_subtype_id': '0',
           'platform_version': '65536', 'soc_id': '361'}


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module


def oemconfig(libraries):
    """Copies the DSP's optional library when this tablet has one."""
    found = []
    for name in ('vendor', 'dsp'):
        with read_only(name, libraries.parent / 'mnt') as partition:
            for path in sorted(partition.rglob('oemconfig.so')):
                print(f'{name}: {path.relative_to(partition)}')
                found.append((path.parent.name != 'sdsp', path.read_bytes()))
    if found:
        libraries.mkdir(parents=True)
        (libraries / 'oemconfig.so').write_bytes(min(found)[1])
    else:
        print('no oemconfig.so in vendor and dsp: Android has none either')


@contextlib.contextmanager
def read_only(name, root):
    device = os.path.realpath(PARTITIONS / name, strict=True)
    loop = subprocess.run(['losetup', '--read-only', '--find', '--show', device],
                          check=True, text=True, stdout=subprocess.PIPE).stdout.strip()
    try:
        if Path('/sys/block', Path(loop).name, 'ro').read_text().strip() != '1':
            raise SystemExit(f'{loop} for {name} is not read-only')
        where = root / name
        where.mkdir(parents=True)
        subprocess.run(['mount', '-t', 'ext4', '-o', 'ro,noload,nodev,nosuid,noexec', loop, where], check=True)
        try:
            yield where
        finally:
            subprocess.run(['umount', where], check=True)
    finally:
        subprocess.run(['losetup', '--detach', loop], check=True)


def main():
    shared = load('shared', sys.argv[1])
    registry = load('registry', os.environ['TABS6_REGISTRY_TOOL'])
    out = Path(sys.argv[2]) / 'files'
    mounts = Path(sys.argv[2]) / 'mnt'
    for old in (out, mounts):
        if old.exists():
            shutil.rmtree(old)
    sensors = out / 'sensors'
    with read_only('vendor', mounts) as vendor:
        shared.copy_files(vendor / 'etc/sensors/config', sensors / 'config')
        shared.copy(vendor / 'etc/sensors/sns_reg_config', sensors / 'sns_reg.conf')
    with read_only('persist', mounts) as persist:
        source = persist / 'sensors/registry'
        shared.copy_files(source / 'registry', sensors / 'registry')
        if (source / 'sns_reg_version').is_file():
            shared.copy(source / 'sns_reg_version', sensors / 'sns_reg_version')
    shutil.rmtree(mounts)
    # The check knows the registry of the SM8550. What it says here is a hint only.
    try:
        shared.check_registry(sensors)
    except (SystemExit, KeyError, TypeError, ValueError, OSError, AttributeError) as error:
        print(f'note: {type(error).__name__}: {error}')
    number, why = registry.revision(sensors)
    asked = os.environ.get('TABS6_REVISION')
    if asked:
        number, why = None if asked == 'none' else int(asked), 'asked for'
    print(f'board revision for the DSP: {number} ({why})')
    # Android has no ssc_core/ssc_mode here either: SUPPORT_SSC_MODE is off in
    # Samsung's gts6lwifi kernel.
    if number is not None:
        (out / 'ssc_core').mkdir()
        (out / 'ssc_core/ssc_hw_rev').write_text(f'{number}\n')
    if os.environ.get('TABS6_OEMCONFIG'):
        oemconfig(out / 'dsp/sdsp')
    (out / 'socinfo').mkdir()
    for name, value in SOCINFO.items():
        (out / 'socinfo' / name).write_text(value + '\n')
    for path in (out, *out.rglob('*')):
        if len(sys.argv) > 3:
            shutil.chown(path, 'root', sys.argv[3])
        path.chmod(0o750 if path.is_dir() else 0o640)
    count = {name: len(list((sensors / name).iterdir())) for name in ('config', 'registry')}
    print(f"copied {count['config']} configuration files and {count['registry']} registry entries")


if __name__ == '__main__':
    main()
