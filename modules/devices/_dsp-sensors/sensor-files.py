#!/usr/bin/env python3
"""Lay out what the sensor part of the audio DSP reads, for hexagonrpcd.

    sensor-files.py PROVISION DIR

PROVISION is the port's ubuntu-gts9u-fingerprint-provision: it finds the logical
partitions inside `super` and mounts them read only. DIR gets

    sensors/config, sensors/sns_reg.conf    vendor in super: etc/sensors
    sensors/registry, sns_reg_version       persist: sensors/registry
    dsp/adsp                                dsp: adsp, the sensor libraries
    socinfo                                 what Android says about the board

The DSP makes the registry again when it is not complete or when a file in config
has another time than the registry noted. hexagonrpcd cannot serve the end of that,
and then there are no sensors. So the times must stay, and a registry that is not
complete is an error here.
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys

SOCINFO = {'hw_platform': 'MTP', 'platform_subtype': '0', 'platform_subtype_id': '0',
           'platform_version': '0', 'soc_id': '519'}


def load(path):
    loader = importlib.machinery.SourceFileLoader('provision', path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader('provision', loader))
    loader.exec_module(module)
    return module


def copy(source, destination):
    """Contents and time only: Android's owner and label mean nothing here."""
    shutil.copyfile(source, destination)
    times = os.stat(source)
    os.utime(destination, ns=(times.st_atime_ns, times.st_mtime_ns))


def copy_files(source, destination, pattern='*'):
    destination.mkdir(parents=True)
    files = [path for path in sorted(source.glob(pattern)) if path.is_file() and not path.is_symlink()]
    if not files:
        raise SystemExit(f'no {pattern} in {source}')
    for path in files:
        copy(path, destination / path.name)


def check_registry(sensors):
    """The registry is complete and belongs to the files in config."""
    if not (sensors / 'registry/sensors_registry').exists():
        raise SystemExit('the registry in persist is not complete')
    noted = json.loads((sensors / 'registry/sns_reg_config').read_text())['sns_reg_config']
    noted = {Path(name).name: int(entry['data']) for name, entry in noted.items() if name != 'owner'}
    found = {path.name: int(path.stat().st_mtime) for path in (sensors / 'config').iterdir()}
    if noted.keys() != found.keys():
        raise SystemExit(f'the registry in persist is for other files: {sorted(noted.keys() ^ found.keys())}')
    for name in noted:
        if noted[name] != found[name]:
            print(f'{name}: time {found[name]} set to {noted[name]}, as the registry noted')
            os.utime(sensors / 'config' / name, (noted[name], noted[name]))


def main():
    provision, out = load(sys.argv[1]), Path(sys.argv[2])
    provision.MOUNT_ROOT = out / 'mnt'
    sensors = out / 'sensors'
    try:
        with provision.Mount('super', extent=provision.super_extent('vendor')) as vendor:
            copy_files(vendor / 'etc/sensors/config', sensors / 'config')
            copy(vendor / 'etc/sensors/sns_reg_config', sensors / 'sns_reg.conf')
        with provision.Mount('persist', None, 'ro,noload') as persist:
            copy_files(persist / 'sensors/registry/registry', sensors / 'registry')
            copy(persist / 'sensors/registry/sns_reg_version', sensors / 'sns_reg_version')
        with provision.Mount('dsp', None, 'ro,noload') as dsp:
            copy_files(dsp / 'adsp', out / 'dsp/adsp', '*sns_*.so')
    except provision.ProvisionError as error:
        raise SystemExit(str(error))
    check_registry(sensors)
    (out / 'socinfo').mkdir()
    for name, value in SOCINFO.items():
        (out / 'socinfo' / name).write_text(value + '\n')
    shutil.rmtree(out / 'mnt', ignore_errors=True)
    for path in (out, *out.rglob('*')):
        shutil.chown(path, 'fastrpc', 'fastrpc')
    print(f'{len(list((sensors / "registry").iterdir()))} registry entries')


if __name__ == '__main__':
    main()
