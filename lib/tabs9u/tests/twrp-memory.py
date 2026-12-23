"""Read a finished installer ZIP with TWRP's own unzip under 1 GiB of memory.

Usage: twrp-memory.py TWRP-gts9u-V2.img INSTALLER.zip

TWRP's unzip holds a whole member in memory before it writes it. With one root
member of 15 GB the kernel killed it, once after the erase. Each run first
proves that the limit works: a ZIP with one large member must fail.

It needs a user session with systemd, because a cgroup sets the limit. qemu-user
runs the arm64 programs, and 16 MiB of each peak are its own.
"""

import gzip
import hashlib
import multiprocessing
import os
import re
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

TWRP_SHA256 = "c71f230a8542d525a46131bcf036a6dc7969f228dabf61e4b2380249b2aaab40"
LIMIT = ["systemd-run", "--user", "--scope", "--quiet", "-p", "MemoryMax=1G", "-p", "MemorySwapMax=0",
         "-p", "OOMPolicy=continue"]


def unpack_ramdisk(image, directory):
    data = Path(image).read_bytes()
    if hashlib.sha256(data).hexdigest() != TWRP_SHA256:
        sys.exit(f"{image} is not TWRP-gts9u-V2.img")
    kernel_size, _, ramdisk_size = struct.unpack_from("<3I", data, 8)
    page = struct.unpack_from("<I", data, 36)[0]
    start = page + (kernel_size + page - 1) // page * page
    ramdisk = gzip.decompress(data[start : start + ramdisk_size])
    subprocess.run(["cpio", "-idm", "--quiet", "--no-absolute-filenames"], input=ramdisk, cwd=directory, check=True)


class Unzip:
    def __init__(self, twrp):
        self.command = [*LIMIT, "qemu-aarch64", "-L", twrp, "-0", "unzip", f"{twrp}/system/bin/ziptool"]
        self.peak = 0

    def __call__(self, sink, *arguments):
        """Give the output to sink. Return the exit code, negative for a signal."""
        process = subprocess.Popen([*self.command, *arguments], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        while block := process.stdout.read1(1 << 20):
            sink(block)
        _, status, usage = os.wait4(process.pid, 0)
        self.peak = max(self.peak, usage.ru_maxrss >> 10)
        return os.waitstatus_to_exitcode(status)

    def stream(self, sink, archive, member):
        code = self(sink, "-p", archive, member)
        if code:
            sys.exit(f"FAIL {member}: TWRP's unzip ended with {code}")

    def read(self, archive, member):
        """For small members only: Linux counts the memory of this process as
        the first peak of the next unzip."""
        data = bytearray()
        self.stream(data.extend, archive, member)
        return bytes(data)


def control(unzip, directory):
    """Without a working limit every ZIP would pass."""
    archive = f"{directory}/control.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as out:
        out.writestr("small", b"small")
        with out.open(zipfile.ZipInfo("root.ext4"), "w", force_zip64=True) as member:
            for _ in range(1536):
                member.write(bytes(1 << 20))
    if unzip.read(archive, "small") != b"small":
        sys.exit("FAIL control: TWRP's unzip does not run here")
    if unzip(lambda _: None, "-p", archive, "root.ext4") == 0:
        sys.exit("FAIL control: a member of 1.5 GiB passed, so the memory limit does not work")
    print("PASS control: a root in one member of 1.5 GiB is refused by the limit")


def main():
    image, archive = sys.argv[1], os.path.realpath(sys.argv[2])
    with tempfile.TemporaryDirectory(prefix="tabs9u-twrp-", dir=os.environ.get("TMPDIR", "/var/tmp")) as directory:
        # In its own process, for the same reason as Unzip.read.
        unpack = multiprocessing.Process(target=unpack_ramdisk, args=(image, directory))
        unpack.start()
        unpack.join()
        if unpack.exitcode:
            sys.exit("FAIL cannot unpack the TWRP image")
        unzip = Unzip(directory)
        control(unzip, directory)

        unzip.peak = 0
        installer = unzip.read(archive, "META-INF/com/google/android/update-binary").decode()
        pieces = re.search(r"^root_pieces='(.*)'$", installer, re.M)
        if not pieces:
            sys.exit("FAIL the root is not in pieces")
        pieces = pieces[1].split()
        listing = bytearray()
        unzip(listing.extend, "-l", archive)
        listed = sorted(name for name in listing.decode().split() if name.startswith("root."))
        if listed != pieces:
            sys.exit(f"FAIL the ZIP has the pieces {listed}, the installer wants {pieces}")
        for line in unzip.read(archive, "SHA256SUMS").decode().splitlines():
            digest, name = line.split()
            image_hash = hashlib.sha256()
            unzip.stream(image_hash.update, archive, name)
            if image_hash.hexdigest() != digest:
                sys.exit(f"FAIL {name} is damaged")
        root = hashlib.sha256()
        for piece in pieces:
            unzip.stream(root.update, archive, piece)
        if f"root_hash={root.hexdigest()}\n" not in installer:
            sys.exit("FAIL the pieces are not the root that the installer wants")
        print(f"PASS {len(pieces)} pieces of the root and the boot images, unzip used at most {unzip.peak} MiB")


if __name__ == "__main__":
    main()
