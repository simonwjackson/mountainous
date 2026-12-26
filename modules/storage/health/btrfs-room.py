"""Fail when a btrfs is about to run out of room for its metadata.

Usage: btrfs-room.py [/sys/fs/btrfs]

Btrfs keeps data and metadata in chunks of their own. When every chunk is given
out, metadata can be full while `df` still shows many free GB. Then even a
delete fails, since it writes metadata too: a clean-up frees nothing (tried on
2026-12-26 with the clean-up of the Nix store). `df` and Beszel's disk alert
see nothing of it. A failed unit does reach Simon, through Beszel.

What is left: the free part of the metadata chunks without the kernel's own
reserve, and the chunks that can still be made. It warns below a tenth of what
the metadata takes now, or below one more reserve, whichever is more.
"""

from pathlib import Path
import sys

GB = 1e9


def number(path):
    return int(path.read_text())


def look(fs):
    """(bytes left for metadata, the least that is fine) of one /sys/fs/btrfs/<uuid>."""
    parts = {}
    for kind in ("data", "metadata", "system", "mixed"):
        folder = fs / "allocation" / kind
        if folder.is_dir():
            parts[kind] = {n: number(folder / n) for n in ("bytes_used", "total_bytes", "disk_total")}
    meta = parts.get("metadata") or parts["mixed"]
    reserve = number(fs / "allocation" / "global_rsv_size")
    size = sum(number(d / "size") * 512 for d in (fs / "devices").iterdir())
    unused = max(0, size - sum(p["disk_total"] for p in parts.values()))
    # Metadata is there twice on most disks: each new byte takes that many.
    copies = meta["disk_total"] / meta["total_bytes"]
    left = meta["total_bytes"] - meta["bytes_used"] - reserve + unused / copies
    return left, max(reserve, meta["bytes_used"] / 10)


def main():
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "/sys/fs/btrfs")
    short = False
    for fs in sorted(p for p in root.glob("*-*-*-*-*") if (p / "allocation").is_dir()):
        left, least = look(fs)
        where = ", ".join(sorted(d.name for d in (fs / "devices").iterdir()))
        print(f"{where}: room for {left / GB:.1f} GB more metadata, fine above {least / GB:.1f}")
        if left < least:
            short = True
            print(
                f"{where} is almost out of room for metadata; then nothing can be written or deleted, "
                "whatever df says. `btrfs balance start -dusage=10 <mount point>` gives chunks back."
            )
    return 1 if short else 0


if __name__ == "__main__":
    sys.exit(main())
