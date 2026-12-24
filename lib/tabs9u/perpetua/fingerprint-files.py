#!/usr/bin/env python3
"""Copy what the secure start needs from this tablet's own partitions.

    fingerprint-files.py PROVISION

PROVISION is the port's ubuntu-gts9u-fingerprint-provision. It copies Samsung's two
daemons with their libraries, the signed applications and the calibration. This adds

    /lib/firmware/spss1p.*          the firmware of the secure processor (apnhlos)
    /mnt/vendor/persist/secnvm      its storage, from persist

The port starts the secure processor with an empty storage. Then it makes new
partitions there, and its counters go on, away from those that Android's copy has.
With the copy it finds the state that it knows, as at each start of Android. The
partitions are mounted read only, so Android's own copy never changes.
"""
import importlib.machinery
import importlib.util
from pathlib import Path
import shutil
import sys

FIRMWARE = Path('/lib/firmware')
STORAGE = Path('/mnt/vendor/persist/secnvm')


def load(path):
    loader = importlib.machinery.SourceFileLoader('provision', path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader('provision', loader))
    loader.exec_module(module)
    return module


def copy_files(source, destination, pattern):
    files = sorted(path for path in source.glob(pattern) if path.is_file())
    if not files:
        raise SystemExit(f'no {pattern} in {source}')
    for path in files:
        temporary = destination / (path.name + '.new')
        shutil.copyfile(path, temporary)
        temporary.replace(destination / path.name)
    print(f'{len(files)} files to {destination}')


def main():
    provision = load(sys.argv[1])
    provision.ensure_nvm_dirs()
    try:
        # Only once: from then on this copy is the current one.
        if not any(STORAGE.iterdir()):
            with provision.Mount('persist', None, 'ro,noload') as persist:
                copy_files(persist / 'secnvm', STORAGE, '*')
        with provision.Mount('apnhlos', 'vfat') as firmware:
            copy_files(firmware / 'image', FIRMWARE, 'spss1p.*')
        provision.provision()
    except provision.ProvisionError as error:
        raise SystemExit(str(error))


if __name__ == '__main__':
    main()
