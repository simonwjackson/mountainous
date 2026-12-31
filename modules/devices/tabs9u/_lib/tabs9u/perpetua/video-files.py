#!/usr/bin/env python3
"""Copy the firmware of the video decoder from this tablet's own vendor partition.

    video-files.py PROVISION

PROVISION is the port's ubuntu-gts9u-fingerprint-provision: it finds the logical
partitions inside `super` and mounts them read only. TrustZone starts the decoder
only with the file that Samsung signed. It is Samsung's: it goes to /lib/firmware,
never into Git or the Nix store.
"""
import hashlib
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import shutil
import sys
import tempfile

SOURCE = 'firmware/vpu30_4v.mbn'
TARGET = Path('/lib/firmware/qcom/vpu/vpu30_4v.mbn')
# X910XXS5CYG1. Another version of Android has another file, and that is no error.
KNOWN = 'e3f01d7f622a0f92269949f338a4b714f3092b50a334e73999448bef9be9f208'


def load(path):
    loader = importlib.machinery.SourceFileLoader('provision', path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader('provision', loader))
    loader.exec_module(module)
    return module


def install(source, target):
    """Copy SOURCE to TARGET in one step, and return its hash."""
    data = source.read_bytes()
    if data[:4] != b'\x7fELF':
        raise SystemExit(f'{source.name} in the vendor partition is not a firmware file')
    digest = hashlib.sha256(data).hexdigest()
    if target.is_file() and target.read_bytes() == data:
        return digest
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    new = target.with_name(target.name + '.new')
    with open(new, 'wb', opener=lambda path, flags: os.open(path, flags, 0o600)) as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    new.replace(target)
    return digest


def main():
    provision = load(sys.argv[1])
    provision.MOUNT_ROOT = Path(tempfile.mkdtemp(prefix='tabs9u-video-', dir='/run'))
    try:
        with provision.Mount('super', extent=provision.super_extent('vendor')) as vendor:
            digest = install(vendor / SOURCE, TARGET)
    except (provision.ProvisionError, FileNotFoundError) as error:
        raise SystemExit(str(error))
    finally:
        shutil.rmtree(provision.MOUNT_ROOT, ignore_errors=True)
    print(f'{TARGET}: sha256 {digest}, ' + ('the tested one' if digest == KNOWN else 'NOT the tested one'))


if __name__ == '__main__':
    main()
