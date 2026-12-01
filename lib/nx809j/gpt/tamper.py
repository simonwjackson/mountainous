#!/usr/bin/env python3
"""Test helper for gpt/check.nix: write a copy of a GPT (primary.bin,
backup.bin) with one forbidden difference, with valid CRCs, so that only
`nx809j-gpt verify` can catch it.

Usage: tamper.py CASE IN_DIR OUT_DIR
"""
import importlib.util
import os
import struct
import sys

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("gpt", os.path.join(here, "nx809j-gpt.py"))
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)


def entry_field(e, off, fmt, value):
    raw = bytearray(e.raw)
    struct.pack_into(fmt, raw, off, value)
    return g.Entry(raw)


def by_name(entries, name):
    return [i for i, e in enumerate(entries) if not e.empty and e.name == name][0]


def main(case, src, dst):
    t = g.Table(open(src + "/primary.bin", "rb").read(), open(src + "/backup.bin", "rb").read())
    es = list(t.entries)
    hdr = None
    if case == "other-start":
        i = by_name(es, "metadata")
        es[i] = entry_field(es[i], 32, "<Q", es[i].first + 1)
    elif case == "other-type":
        i = by_name(es, "persist")
        es[i] = entry_field(es[i], 0, "<16s", g.guid_bytes("0fc63daf-8483-4772-8e79-3d69d8477de4"))
    elif case == "other-uid":
        i = by_name(es, "super")
        es[i] = entry_field(es[i], 16, "<16s", bytes(range(16)))
    elif case == "other-attrs":
        i = by_name(es, "misc")
        es[i] = entry_field(es[i], 48, "<Q", 1 << 60)
    elif case == "other-name":
        i = by_name(es, "frp")
        es[i] = entry_field(es[i], 56, "<72s", "frq".encode("utf-16-le") + bytes(66))
    elif case == "userdata-start":
        i = by_name(es, "userdata")
        es[i] = entry_field(es[i], 32, "<Q", es[i].first + 256)
    elif case == "esp-size":
        i, j = by_name(es, "esp"), by_name(es, "linux")
        es[i] = entry_field(es[i], 40, "<Q", es[i].last + 256)
        es[j] = entry_field(es[j], 32, "<Q", es[j].first + 256)
    elif case == "linux-short":
        i = by_name(es, "linux")
        es[i] = entry_field(es[i], 40, "<Q", es[i].last - 1)
    elif case == "extra-entry":
        free = [i for i, e in enumerate(es) if e.empty]
        es[free[0]] = g.Entry.make("0fc63daf-8483-4772-8e79-3d69d8477de4", "11111111-2222-3333-4444-555555555555",
                                   1, 1, 0, "extra")
    elif case == "disk-guid":
        hdr = ("disk", bytes(range(16)))
    elif case == "last-usable":
        hdr = ("last", t.ph.last - 1)
    else:
        sys.exit("unknown case " + case)
    if hdr is not None:
        setattr(t.ph, hdr[0], hdr[1])
        setattr(t.bh, hdr[0], hdr[1])
    p, b = t.serialize(es)
    os.makedirs(dst, exist_ok=True)
    open(dst + "/primary.bin", "wb").write(p)
    open(dst + "/backup.bin", "wb").write(b)


if __name__ == "__main__":
    main(*sys.argv[1:])
