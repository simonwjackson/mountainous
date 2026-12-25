"""check-bundle.py must accept a good bundle and refuse each damaged one.

Usage: bundle.py CHECKER BUNDLE DTB BOOTCONFIG
"""

import hashlib
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

checker, bundle, dtb, bootconfig = sys.argv[1:]
dtb_bytes = Path(dtb).read_bytes()
good = Path(bundle, "vendor_boot.img").read_bytes()
cmdline = good[28:2076].split(b"\0", 1)[0]


def run(directory, cmdline_text=cmdline, digest=hashlib.sha256(dtb_bytes).hexdigest()):
    cmdline_file = Path(directory, "cmdline.txt")
    cmdline_file.write_bytes(cmdline_text)
    result = subprocess.run(
        [sys.executable, checker, directory, dtb, digest, str(cmdline_file), bootconfig],
        capture_output=True, text=True, timeout=60,
    )
    return result.returncode, result.stderr


def replace(old, new):
    def change(data):
        assert old in data, old
        return data.replace(old, new.ljust(len(old), b"\0"))
    return change


def line(old, new):
    """Damage the packed command line and the source in the same way."""
    changed = cmdline.replace(old, new)
    assert changed != cmdline, old
    return "vendor_boot", lambda data: data[:28] + changed.ljust(2048, b"\0") + data[2076:], changed


def init(old, new):
    """Change /init in the packed ramdisk. The length must stay the same."""
    def change(data):
        size = struct.unpack_from("<I", data, 12)[0]
        lz4 = lambda flags, text: subprocess.run(["lz4", *flags], input=text, capture_output=True, check=True).stdout
        ramdisk = lz4(["-l", "-12", "-c"], replace(old, new.ljust(len(old)))(lz4(["-dc"], data[4096 : 4096 + size])))
        return (data[:12] + struct.pack("<I", len(ramdisk)) + data[16:4096] + ramdisk).ljust(len(data), b"\0")
    return "init_boot", change


CASES = [
    ("calls busybox without a path", *init(b"\n/bin/busybox --install", b"\nbusybox --install")),
    ("does not mount /proc", *init(b"mount -t proc ", b"mount -t tmpfs")),
    ("no /init for busybox", *init(b"#!/bin/busybox sh", b"#!/bin/sh")),
    ("vendor_boot has DTB", "vendor_boot", replace(dtb_bytes, dtb_bytes[:-2] + b"X\n")),
    ("boot does not have the DTB", "boot", replace(dtb_bytes, dtb_bytes[:-2] + b"X\n")),
    ("boot has no ANDROID!", "boot", lambda data: b"X" + data[1:]),
    ("dtbo has", "dtbo", lambda data: data[:-4096]),
    ("dtbo is a DT table", "dtbo", lambda data: b"\xd7\xb7\xab\x1e" + data[4:]),
    ("not legacy LZ4", "init_boot", replace(b"\x02\x21\x4c\x18", b"\x1f\x8b\x08\x00")),
    ("another bootconfig", "vendor_boot", replace(b"soc/1d84000.ufshc", b"soc/0000000.ufshc")),
    ("another command line", "vendor_boot", replace(b"rootwait", b"rootwalt")),
    # What images.nix packs when its sed does not match any more.
    ("no root=LABEL=TABS9U_ROOT", *line(b"root=LABEL=TABS9U_ROOT rw bootconfig", b"root=LABEL=UBTS9U_UFS")),
    ("does not enable landlock", *line(b"lsm=landlock,", b"lsm=")),
    ("no loglevel=7", *line(b"loglevel=7", b"loglevel=3")),
    ("has quiet", *line(b"loglevel=7", b"loglevel=7 quiet")),
    ("no msm.separate_gpu_kms=1", *line(b"msm.separate_gpu_kms=1 ", b"")),
]

with tempfile.TemporaryDirectory() as directory:
    for path in Path(bundle).glob("*.img"):
        shutil.copyfile(path, Path(directory, path.name))
    code, error = run(directory)
    assert code == 0, error
    code, error = run(directory, digest="0" * 64)
    assert code != 0 and "vendor_boot has DTB" in error, error
    for reason, name, change, *text in CASES:
        image = Path(directory, f"{name}.img")
        original = image.read_bytes()
        image.write_bytes(change(original))
        code, error = run(directory, *text)
        assert code != 0 and reason in error, (reason, code, error)
        image.write_bytes(original)
        print("ok: refuses", reason)
