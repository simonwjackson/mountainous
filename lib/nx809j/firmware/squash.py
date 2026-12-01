#!/usr/bin/env python3
"""Squash <name>.mdt + <name>.bNN into one <name>.mbn ELF.

squash() is copied unchanged from the port's scripts/pack-firmware.py
(Reixo0/nx809j-mainline 6a674f0), which does the same as
linux-msm/pil-squasher. Segments without a .bNN file (headers and hash,
already inside the .mdt) are left as they are.

Usage: squash.py <name.mdt> <name.mbn>
"""
import struct
import sys
from pathlib import Path


def squash(mdt: Path, dst: Path):
    """Rebuild a full ELF from <name>.mdt (headers) + <name>.bNN (segments)."""
    data = bytearray(mdt.read_bytes())
    if data[:4] != b"\x7fELF":
        raise ValueError(f"{mdt} is not an ELF")
    is64 = data[4] == 2
    if is64:
        phoff, = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
    else:
        phoff, = struct.unpack_from("<I", data, 0x1c)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x2a)
    for i in range(phnum):
        ph = phoff + i * phentsize
        if is64:
            p_offset, = struct.unpack_from("<Q", data, ph + 8)
            p_filesz, = struct.unpack_from("<Q", data, ph + 32)
        else:
            p_offset, = struct.unpack_from("<I", data, ph + 4)
            p_filesz, = struct.unpack_from("<I", data, ph + 16)
        if not p_filesz:
            continue
        seg = mdt.with_suffix(f".b{i:02d}")
        if not seg.exists():
            continue  # segment 0/1 (headers, hash) are already inside the .mdt
        blob = seg.read_bytes()
        end = p_offset + len(blob)
        if len(data) < end:
            data.extend(b"\0" * (end - len(data)))
        data[p_offset:end] = blob
    dst.write_bytes(data)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    squash(Path(sys.argv[1]), Path(sys.argv[2]))
