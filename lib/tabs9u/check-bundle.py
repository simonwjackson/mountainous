"""Check the four boot images before anyone can flash them.

Ported from scripts/validate-bundle.sh of the gts9u Ubuntu port. Usage:
check-bundle.py BUNDLE DTB DTB_SHA256 CMDLINE BOOTCONFIG
"""

import hashlib
import struct
import sys
from pathlib import Path

SIZES = {"boot": 100663296, "init_boot": 8388608, "vendor_boot": 100663296, "dtbo": 16777216}


def check(ok, text):
    if not ok:
        sys.exit(f"tabs9u bundle: {text}. Do not flash it.")


def vendor_boot(data):
    """Return the command line, DTB and bootconfig of a v4 vendor_boot image."""
    check(data[:8] == b"VNDRBOOT", "vendor_boot has no VNDRBOOT header")
    version, page, _, _, ramdisk_size = struct.unpack_from("<5I", data, 8)
    check(version == 4, f"vendor_boot has header version {version}, not 4")
    cmdline = data[28:2076].split(b"\0", 1)[0].decode()
    header_size, dtb_size = struct.unpack_from("<2I", data, 2096)
    table_size, _, _, bootconfig_size = struct.unpack_from("<4I", data, 2112)

    def pages(size):
        return (size + page - 1) // page * page

    start = pages(header_size) + pages(ramdisk_size)
    dtb = data[start : start + dtb_size]
    start += pages(dtb_size) + pages(table_size)
    return cmdline, dtb, data[start : start + bootconfig_size].split(b"\0", 1)[0].decode()


def main():
    bundle, dtb_file, dtb_sha256, cmdline_file, bootconfig_file = sys.argv[1:]
    images = {name: (Path(bundle) / f"{name}.img").read_bytes() for name in SIZES}
    for name, size in SIZES.items():
        check(len(images[name]) == size, f"{name} has {len(images[name])} bytes, not {size}")
    check(images["boot"][:8] == b"ANDROID!", "boot has no ANDROID! header")
    check(images["init_boot"][:8] == b"ANDROID!", "init_boot has no ANDROID! header")
    # Linux rejects any other compression after ABL joins the ramdisks.
    check(images["init_boot"][4096:4100] == b"\x02\x21\x4c\x18", "the init ramdisk is not legacy LZ4")
    # With a DT table here ABL uses its own overlays and rejects our DTB.
    check(images["dtbo"][:4] != b"\xd7\xb7\xab\x1e", "dtbo is a DT table")

    cmdline, dtb, bootconfig = vendor_boot(images["vendor_boot"])
    digest = hashlib.sha256(dtb).hexdigest()
    # Samsung's ABL resets on any DTB with another structure, before Linux can
    # log. This hash is the only DTB that has started on the hardware.
    check(digest == dtb_sha256, f"vendor_boot has DTB {digest}, not {dtb_sha256}")
    check(dtb == Path(dtb_file).read_bytes(), "vendor_boot has another DTB than the kernel build")
    check(dtb in images["boot"], "boot does not have the DTB behind the kernel")
    check(b"__symbols__" in dtb, "the DTB has no __symbols__, so ABL rejects it")

    check(cmdline == " ".join(Path(cmdline_file).read_text().split()), "vendor_boot has another command line")
    words = cmdline.split()
    for word in ("root=LABEL=TABS9U_ROOT", "rw", "bootconfig", "rootwait", "msm.separate_gpu_kms=1", "loglevel=7"):
        check(word in words, f"the command line has no {word}")
    check(sum(word.startswith("root=") for word in words) == 1, "the command line has more than one root=")
    check(any(w.startswith("lsm=landlock,") for w in words), "the command line does not enable landlock")
    # A quiet boot leaves TWRP's /proc/last_kmsg empty.
    check("quiet" not in words, "the command line has quiet")
    for text in ("UBTS9U", "ignore_console_null", "pmos.", "ttyMSM"):
        check(text not in cmdline, f"the command line still has {text}")
    check(bootconfig.strip() == Path(bootconfig_file).read_text().strip(), "vendor_boot has another bootconfig")
    print("tabs9u bundle: all checks passed")


main()
