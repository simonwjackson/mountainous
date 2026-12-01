#!/usr/bin/env python3
"""The one LUN 0 partition-table change for the NX809J (asama).

userdata shrinks to 64 GiB; after it come two new partitions:

    esp    1 GiB   EFI System    (FAT32, 4096-byte sectors, label esp)
    linux  the rest Linux filesystem (ext4, label linux)

Every other partition keeps its exact bytes: start, end, type GUID, unique
GUID, attributes and name. The headers keep every field but their CRCs. The
tool refuses to write a table that differs in anything else.

It reads and writes files only. It never opens a device. The parent session
reads the raw GPT sectors from the phone with edl-ng (README.md, "Partition
table") and later writes the result.

Subcommands:
  synth  --gpt-txt T --out D
         Build LUN 0's primary and backup GPT sectors from edl-ng's printgpt
         log (for the synthetic test disk). Attributes are not in the log:
         they are 0, which the logged CRCs then confirm or refute.
  check  --primary P --backup B [--gpt-txt T]
         Parse raw sectors, verify signatures and CRCs, and (with T) that
         every field edl-ng logged matches.
  build  --primary P --backup B --gpt-txt T --out D
         Write D/primary.bin and D/backup.bin (same sector ranges as the
         inputs) with the change, D/diff.txt, and verify them (as `verify`).
  verify --old-primary P --old-backup B --new-primary P2 --new-backup B2
         Exit 0 only if the new table is exactly the old one plus the change.
  show   --primary P --backup B
         Print the table.

Sector ranges (4096-byte logical sectors, LUN 0):
  primary.bin  LBA 0 .. first_usable-1   (protective MBR, header, entries)
  backup.bin   LBA last_usable+1 .. backup_lba (entries, backup header)
"""
import argparse
import re
import struct
import sys
import uuid
import zlib

SECTOR = 4096
LUN = 0
GIB = 1 << 30

# Values of the change. Sizes from the bring-up brief (2026-11-30).
USERDATA = "userdata"
USERDATA_BYTES = 64 * GIB
NEW = [
    # name, size in bytes (None: up to last usable), type GUID, unique GUID
    ("esp", 1 * GIB, "c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "6e5f1b2c-8d3a-4c71-9f2e-0b4a7d9c3e15"),
    ("linux", None, "0fc63daf-8483-4772-8e79-3d69d8477de4", "a3c8e9d4-2b17-4f60-8e5a-91d2c7f4b806"),
]
# EFI System: UEFI spec 2.10 table 5-7. Linux filesystem data: the
# Discoverable Partitions Specification. The two unique GUIDs were generated
# once (uuidgen, 2026-11-30) and are fixed so that every run gives the same
# bytes.

HDR = struct.Struct("<8sIIIIQQQQ16sQIII")  # 92 bytes
ENT = struct.Struct("<16s16sQQQ72s")  # 128 bytes
SIG = b"EFI PART"


class Refuse(Exception):
    pass


def guid_bytes(s):
    return uuid.UUID(s).bytes_le


def guid_str(b):
    return str(uuid.UUID(bytes_le=bytes(b)))


def crc(b):
    return zlib.crc32(b) & 0xFFFFFFFF


class Header:
    FIELDS = (
        "sig", "rev", "size", "crc", "reserved", "current", "backup",
        "first", "last", "disk", "array", "count", "esize", "acrc",
    )

    def __init__(self, raw):
        if len(raw) < HDR.size:
            raise Refuse("header truncated")
        vals = HDR.unpack_from(raw, 0)
        for k, v in zip(self.FIELDS, vals):
            setattr(self, k, v)
        self.tail = bytes(raw[HDR.size:SECTOR])
        if self.sig != SIG:
            raise Refuse("no GPT signature")
        if self.size != 92:
            raise Refuse("header size %d, expected 92" % self.size)
        if any(self.tail):
            raise Refuse("header sector has bytes after the 92-byte header")
        want = self.compute_crc()
        if want != self.crc:
            raise Refuse("header CRC %08x, computed %08x" % (self.crc, want))

    def pack(self, crc_value=None):
        vals = [getattr(self, k) for k in self.FIELDS]
        if crc_value is not None:
            vals[3] = crc_value
        return HDR.pack(*vals)

    def compute_crc(self):
        return crc(self.pack(crc_value=0))

    def sector(self):
        self.crc = self.compute_crc()
        return self.pack() + bytes(SECTOR - HDR.size)

    def items(self):
        return {k: getattr(self, k) for k in self.FIELDS}


class Entry:
    def __init__(self, raw):
        self.raw = bytes(raw)
        t, u, self.first, self.last, self.attrs, name = ENT.unpack(raw)
        self.type, self.uid = t, u
        self.name = name.decode("utf-16-le").split("\0", 1)[0]

    @property
    def empty(self):
        return self.type == bytes(16)

    @staticmethod
    def make(type_guid, uid, first, last, attrs, name):
        n = name.encode("utf-16-le")
        if len(n) > 72:
            raise Refuse("name too long: %s" % name)
        return Entry(ENT.pack(guid_bytes(type_guid), guid_bytes(uid), first, last, attrs, n + bytes(72 - len(n))))

    def describe(self):
        return "%-16s %10d-%-10d (%10.2f MiB) type %s uid %s attrs %016x" % (
            self.name, self.first, self.last, (self.last - self.first + 1) * SECTOR / (1 << 20),
            guid_str(self.type), guid_str(self.uid), self.attrs)


class Table:
    """LUN 0's GPT as two sector ranges, primary and backup."""

    def __init__(self, primary, backup):
        self.primary_raw = bytes(primary)
        self.backup_raw = bytes(backup)
        if len(primary) % SECTOR or len(backup) % SECTOR:
            raise Refuse("input sizes are not whole 4096-byte sectors")
        self.ph = Header(primary[SECTOR:2 * SECTOR])
        if self.ph.current != 1:
            raise Refuse("primary header is not at LBA 1")
        if len(primary) != self.ph.first * SECTOR:
            raise Refuse("primary.bin must hold LBA 0..%d (%d bytes), has %d" % (
                self.ph.first - 1, self.ph.first * SECTOR, len(primary)))
        self.backup_start = self.ph.last + 1
        if len(backup) != (self.ph.backup - self.backup_start + 1) * SECTOR:
            raise Refuse("backup.bin must hold LBA %d..%d" % (self.backup_start, self.ph.backup))
        self.bh = Header(backup[-SECTOR:])
        if self.bh.current != self.ph.backup or self.bh.backup != 1:
            raise Refuse("backup header LBAs do not mirror the primary")
        if self.ph.esize != ENT.size or self.bh.esize != ENT.size:
            raise Refuse("entry size is not 128")
        self.array_bytes = self.ph.count * self.ph.esize
        self.p_array = self._slice(primary, 0, self.ph.array)
        self.b_array = self._slice(backup, self.backup_start, self.bh.array)
        if crc(self.p_array) != self.ph.acrc:
            raise Refuse("primary entry array CRC mismatch")
        if crc(self.b_array) != self.bh.acrc:
            raise Refuse("backup entry array CRC mismatch")
        if self.p_array != self.b_array:
            raise Refuse("primary and backup entry arrays differ")
        for k in ("rev", "size", "first", "last", "disk", "count", "esize", "acrc"):
            if getattr(self.ph, k) != getattr(self.bh, k):
                raise Refuse("primary and backup headers differ in %s" % k)
        self.entries = [Entry(self.p_array[i:i + ENT.size]) for i in range(0, self.array_bytes, ENT.size)]
        # The protective MBR and every padding byte are carried over as read.
        self.mbr = primary[:SECTOR]

    def _slice(self, buf, buf_lba, lba):
        off = (lba - buf_lba) * SECTOR
        if off < 0 or off + self.array_bytes > len(buf):
            raise Refuse("entry array at LBA %d is outside the input" % lba)
        return bytes(buf[off:off + self.array_bytes])

    def used(self):
        return [(i, e) for i, e in enumerate(self.entries) if not e.empty]

    def serialize(self, entries):
        array = b"".join(e.raw for e in entries)
        assert len(array) == self.array_bytes
        acrc = crc(array)
        primary = bytearray(self.primary_raw)
        backup = bytearray(self.backup_raw)
        off = self.ph.array * SECTOR
        primary[off:off + len(array)] = array
        off = (self.bh.array - self.backup_start) * SECTOR
        backup[off:off + len(array)] = array
        for h, buf, at in ((self.ph, primary, SECTOR), (self.bh, backup, len(backup) - SECTOR)):
            h2 = Header(h.sector())
            h2.acrc = acrc
            buf[at:at + SECTOR] = h2.sector()
        return bytes(primary), bytes(backup)

    def describe(self):
        h = self.ph
        out = ["disk %s, %d-byte sectors, usable LBA %d-%d, backup header LBA %d, backup array LBA %d, %d slots" % (
            guid_str(h.disk), SECTOR, h.first, h.last, h.backup, self.bh.array, h.count)]
        for i, e in self.used():
            out.append("%3d %s" % (i + 1, e.describe()))
        return "\n".join(out)


# --- edl-ng printgpt log ----------------------------------------------------

def parse_gpt_txt(path, lun=LUN):
    """LUN `lun`'s header fields and partitions from an edl-ng printgpt log."""
    hdr, parts, cur = {}, [], None
    section = None
    for line in open(path, encoding="utf-8", errors="replace"):
        m = re.search(r"--- (GPT Header|Partitions) LUN (\d+) ---", line)
        if m:
            section = (m.group(1), int(m.group(2)))
            continue
        if section is None or section[1] != lun:
            continue
        body = re.sub(r"^\S+ \[\w+\]\s+", "", line.rstrip("\n"))
        if section[0] == "GPT Header":
            m = re.match(r"([A-Za-z0-9 ]+): (.*)$", body)
            if m:
                hdr[m.group(1).strip()] = m.group(2).strip()
        else:
            m = re.match(r"\s*Name: (.*)$", body)
            if m:
                cur = {"name": m.group(1).strip()}
                parts.append(cur)
                continue
            m = re.match(r"\s*Type: (\S+)", body)
            if m and cur is not None:
                cur["type"] = m.group(1)
                continue
            m = re.match(r"\s*UID:\s+(\S+)", body)
            if m and cur is not None:
                cur["uid"] = m.group(1)
                continue
            m = re.match(r"\s*LBA:\s+(\d+)-(\d+)", body)
            if m and cur is not None:
                cur["first"], cur["last"] = int(m.group(1)), int(m.group(2))
    need = ("Signature", "Revision", "Header Size", "Header CRC32", "Current LBA", "Backup LBA",
            "First Usable LBA", "Last Usable LBA", "Disk GUID", "Partition Array LBA",
            "Partition Entry Count", "Partition Entry Size", "Partition Array CRC32")
    missing = [k for k in need if k not in hdr]
    if missing:
        raise Refuse("%s: LUN %d header lacks %s" % (path, lun, ", ".join(missing)))
    for p in parts:
        if not all(k in p for k in ("type", "uid", "first", "last")):
            raise Refuse("%s: incomplete entry %r" % (path, p))
    return hdr, parts


def compare_gpt_txt(table, path, crcs=True):
    """Every field edl-ng logged must match the raw table. Without `crcs` the
    two CRCs are not compared: a synthetic table has no attribute bits (the
    log does not carry them), so its CRCs cannot match the phone's."""
    hdr, parts = parse_gpt_txt(path)
    h = table.ph
    checks = [
        ("Signature", struct.unpack("<Q", h.sig)[0], int(hdr["Signature"])),
        ("Revision", h.rev, int(hdr["Revision"], 16)),
        ("Header Size", h.size, int(hdr["Header Size"])),
        ("Header CRC32", h.crc, int(hdr["Header CRC32"], 16)),
        ("Current LBA", h.current, int(hdr["Current LBA"])),
        ("Backup LBA", h.backup, int(hdr["Backup LBA"])),
        ("First Usable LBA", h.first, int(hdr["First Usable LBA"])),
        ("Last Usable LBA", h.last, int(hdr["Last Usable LBA"])),
        ("Disk GUID", guid_str(h.disk), hdr["Disk GUID"].lower()),
        ("Partition Array LBA", h.array, int(hdr["Partition Array LBA"])),
        ("Partition Entry Count", h.count, int(hdr["Partition Entry Count"])),
        ("Partition Entry Size", h.esize, int(hdr["Partition Entry Size"])),
        ("Partition Array CRC32", h.acrc, int(hdr["Partition Array CRC32"], 16)),
    ]
    if not crcs:
        checks = [c for c in checks if "CRC32" not in c[0]]
    bad = ["%s: raw %s, log %s" % (k, a, b) for k, a, b in checks if a != b]
    used = table.used()
    if len(used) != len(parts):
        bad.append("raw has %d partitions, log %d" % (len(used), len(parts)))
    for (i, e), p in zip(used, parts):
        for k, a, b in (("name", e.name, p["name"]), ("type", guid_str(e.type), p["type"].lower()),
                        ("uid", guid_str(e.uid), p["uid"].lower()), ("first", e.first, p["first"]),
                        ("last", e.last, p["last"])):
            if a != b:
                bad.append("slot %d %s: raw %s, log %s" % (i + 1, k, a, b))
    if bad:
        raise Refuse("the raw table is not the one in %s:\n  %s" % (path, "\n  ".join(bad)))


def synth(gpt_txt):
    """Primary and backup sectors for LUN 0 from the log alone. The log has
    no attribute bits: the synthetic entries carry 0, so the array and header
    CRCs differ from the phone's (checked 2026-11-30: no uniform attribute
    value reproduces the logged array CRC 011D82FA). That is why the real
    change needs the raw sectors from the phone."""
    hdr, parts = parse_gpt_txt(gpt_txt)
    count, esize = int(hdr["Partition Entry Count"]), int(hdr["Partition Entry Size"])
    first, last = int(hdr["First Usable LBA"]), int(hdr["Last Usable LBA"])
    backup_lba = int(hdr["Backup LBA"])
    entries = [Entry.make(p["type"], p["uid"], p["first"], p["last"], 0, p["name"]) for p in parts]
    entries += [Entry(bytes(ENT.size))] * (count - len(entries))
    array = b"".join(e.raw for e in entries)
    # Protective MBR: one 0xEE partition over the whole LUN (capped).
    mbr = bytearray(SECTOR)
    total = backup_lba + 1
    mbr[446:462] = struct.pack("<B3sB3sII", 0, b"\x00\x02\x00", 0xEE, b"\xff\xff\xff", 1, min(total - 1, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xaa"

    def header(current, other, array_lba):
        raw = HDR.pack(SIG, int(hdr["Revision"], 16), 92, 0, 0, current, other, first, last,
                       guid_bytes(hdr["Disk GUID"]), array_lba, count, esize, crc(array))
        c = crc(raw)
        return raw[:16] + struct.pack("<I", c) + raw[20:] + bytes(SECTOR - 92)

    primary = bytearray(first * SECTOR)
    primary[:SECTOR] = mbr
    primary[SECTOR:2 * SECTOR] = header(1, backup_lba, int(hdr["Partition Array LBA"]))
    a = int(hdr["Partition Array LBA"]) * SECTOR
    primary[a:a + len(array)] = array
    backup_start = last + 1
    backup = bytearray((backup_lba - backup_start + 1) * SECTOR)
    # The log does not give the backup array's LBA. The primary reserves
    # LBA 2-5 for its array; the synthetic backup mirrors that at
    # last_usable+1. The real tool reads the real value from the phone.
    backup[0:len(array)] = array
    backup[-SECTOR:] = header(backup_lba, 1, backup_start)
    return bytes(primary), bytes(backup)


# --- the change ---------------------------------------------------------------

def change(table):
    used = table.used()
    names = [e.name for _, e in used]
    if names.count(USERDATA) != 1:
        raise Refuse("expected exactly one %s partition, found %d" % (USERDATA, names.count(USERDATA)))
    for name, *_ in NEW:
        if name in names:
            raise Refuse("a partition named %s already exists: the table was already changed" % name)
    ui = [i for i, e in used if e.name == USERDATA][0]
    ud = table.entries[ui]
    if ud.last != table.ph.last:
        raise Refuse("userdata does not end at the last usable LBA (%d != %d)" % (ud.last, table.ph.last))
    if any(e.first > ud.first for _, e in used):
        raise Refuse("userdata is not the last partition on the LUN")
    new_last = ud.first + USERDATA_BYTES // SECTOR - 1
    if new_last >= ud.last:
        raise Refuse("userdata is already %d sectors or smaller" % (USERDATA_BYTES // SECTOR))
    entries = list(table.entries)
    raw = bytearray(ud.raw)
    struct.pack_into("<Q", raw, 40, new_last)
    entries[ui] = Entry(raw)
    nxt = new_last + 1
    free = [i for i, e in enumerate(entries) if e.empty and i > max(i for i, _ in used)]
    if len(free) < len(NEW):
        raise Refuse("no free entry slots after the last partition")
    for (name, size, tguid, uguid), slot in zip(NEW, free):
        last = table.ph.last if size is None else nxt + size // SECTOR - 1
        if last > table.ph.last or last < nxt:
            raise Refuse("%s does not fit" % name)
        entries[slot] = Entry.make(tguid, uguid, nxt, last, 0, name)
        nxt = last + 1
    return entries


def verify(old, new):
    """Refuse anything but: userdata's last LBA, and the two NEW entries in
    previously empty slots. Headers equal except CRCs."""
    errs = []
    for which, a, b in (("primary", old.ph, new.ph), ("backup", old.bh, new.bh)):
        for k, va in a.items().items():
            if k in ("crc", "acrc"):
                continue
            if getattr(b, k) != va:
                errs.append("%s header field %s changed" % (which, k))
    if old.mbr != new.mbr:
        errs.append("protective MBR changed")
    for buf_a, buf_b, which, keep in (
        (old.primary_raw, new.primary_raw, "primary", [(1, 1), (old.ph.array, old.ph.array)]),
        (old.backup_raw, new.backup_raw, "backup",
         [(old.ph.backup - old.backup_start, old.ph.backup - old.backup_start),
          (old.bh.array - old.backup_start, old.bh.array - old.backup_start)]),
    ):
        # Bytes outside the header sector and the entry array must be equal.
        skip = set()
        for s, _ in keep:
            skip.add(s)
        for s in range(len(buf_a) // SECTOR):
            if s in skip:
                continue
            if buf_a[s * SECTOR:(s + 1) * SECTOR] != buf_b[s * SECTOR:(s + 1) * SECTOR]:
                errs.append("%s sector %d changed outside the header and the entry array" % (which, s))
    new_names = {n for n, *_ in NEW}
    seen_new = set()
    ud_first = None
    for i, (a, b) in enumerate(zip(old.entries, new.entries)):
        if a.raw == b.raw:
            continue
        if not a.empty and a.name == USERDATA:
            ra, rb = bytearray(a.raw), bytearray(b.raw)
            rb[40:48] = ra[40:48]
            if ra != rb:
                errs.append("userdata changed in more than its last LBA")
            if b.last >= a.last:
                errs.append("userdata did not shrink")
            if (b.last - b.first + 1) * SECTOR != USERDATA_BYTES:
                errs.append("userdata is not %d bytes" % USERDATA_BYTES)
            ud_first = b.first
            continue
        if a.empty and b.name in new_names and b.name not in seen_new:
            seen_new.add(b.name)
            continue
        errs.append("slot %d (%s) changed" % (i + 1, a.name or "empty"))
    if seen_new != new_names:
        errs.append("new entries: have %s, want %s" % (sorted(seen_new), sorted(new_names)))
    # The new layout: userdata, esp, linux back to back up to last usable,
    # sizes as specified, nothing overlapping.
    byname = {e.name: e for e in new.entries if not e.empty}
    if not errs and ud_first is not None:
        prev = byname[USERDATA].last
        for name, size, tguid, uguid in NEW:
            e = byname[name]
            if e.first != prev + 1:
                errs.append("%s does not start right after the previous partition" % name)
            if size is not None and (e.last - e.first + 1) * SECTOR != size:
                errs.append("%s is not %d bytes" % (name, size))
            if guid_str(e.type) != tguid or guid_str(e.uid) != uguid or e.attrs != 0:
                errs.append("%s has unexpected GUIDs or attributes" % name)
            prev = e.last
        if prev != new.ph.last:
            errs.append("linux does not end at the last usable LBA")
    spans = sorted((e.first, e.last, e.name) for e in new.entries if not e.empty)
    for (f1, l1, n1), (f2, l2, n2) in zip(spans, spans[1:]):
        if f2 <= l1:
            errs.append("%s overlaps %s" % (n1, n2))
    for f, l, n in spans:
        if f < new.ph.first or l > new.ph.last or l < f:
            errs.append("%s is outside the usable range" % n)
    if errs:
        raise Refuse("refusing the new table:\n  " + "\n  ".join(errs))


def diff_text(old, new):
    out = ["LUN %d, %d-byte sectors" % (LUN, SECTOR), "", "before:", old.describe(), "", "after:", new.describe(), "", "changes:"]
    for i, (a, b) in enumerate(zip(old.entries, new.entries)):
        if a.raw == b.raw:
            continue
        out.append("- %3d %s" % (i + 1, a.describe() if not a.empty else "(empty)"))
        out.append("+ %3d %s" % (i + 1, b.describe()))
    return "\n".join(out) + "\n"


def read(path):
    with open(path, "rb") as f:
        return f.read()


def write(path, data):
    with open(path, "wb") as f:
        f.write(data)


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("synth")
    s.add_argument("--gpt-txt", required=True)
    s.add_argument("--out", required=True)
    s = sub.add_parser("check")
    s.add_argument("--primary", required=True)
    s.add_argument("--backup", required=True)
    s.add_argument("--gpt-txt")
    s = sub.add_parser("show")
    s.add_argument("--primary", required=True)
    s.add_argument("--backup", required=True)
    s = sub.add_parser("build")
    s.add_argument("--primary", required=True)
    s.add_argument("--backup", required=True)
    s.add_argument("--gpt-txt", required=True)
    s.add_argument("--out", required=True)
    s.add_argument("--synthetic", action="store_true",
                   help="input came from `synth`: do not compare the logged CRCs")
    s = sub.add_parser("verify")
    for k in ("old-primary", "old-backup", "new-primary", "new-backup"):
        s.add_argument("--" + k, required=True)
    a = ap.parse_args(argv)
    try:
        if a.cmd == "synth":
            p, b = synth(a.gpt_txt)
            t = Table(p, b)
            compare_gpt_txt(t, a.gpt_txt, crcs=False)
            write(a.out + "/primary.bin", p)
            write(a.out + "/backup.bin", b)
            print(t.describe())
        elif a.cmd == "check":
            t = Table(read(a.primary), read(a.backup))
            if a.gpt_txt:
                compare_gpt_txt(t, a.gpt_txt)
            print(t.describe())
            print("OK")
        elif a.cmd == "show":
            print(Table(read(a.primary), read(a.backup)).describe())
        elif a.cmd == "build":
            old = Table(read(a.primary), read(a.backup))
            compare_gpt_txt(old, a.gpt_txt, crcs=not a.synthetic)
            p, b = old.serialize(change(old))
            new = Table(p, b)
            verify(old, new)
            d = diff_text(old, new)
            write(a.out + "/primary.bin", p)
            write(a.out + "/backup.bin", b)
            write(a.out + "/diff.txt", d.encode())
            sys.stdout.write(d)
            print("OK: wrote %s/primary.bin (LBA 0-%d) and %s/backup.bin (LBA %d-%d)" % (
                a.out, old.ph.first - 1, a.out, old.backup_start, old.ph.backup))
        elif a.cmd == "verify":
            old = Table(read(a.old_primary), read(a.old_backup))
            new = Table(read(a.new_primary), read(a.new_backup))
            verify(old, new)
            print("OK: only userdata's end and the new esp and linux entries differ")
    except Refuse as e:
        print("nx809j-gpt: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
