"""Stops a release of OpenClaw that would change the assistants' stored data, until somebody has released it by name.

Usage: openclaw-stored-data.py ROOT FILE      ROOT: .../lib/openclaw of the gateway; FILE: openclaw-stored-data.json

A gateway brings its databases to its own schema at its first start, and an older one cannot read them any more. The weekly
updater (openclaw-updates.nix) makes no copy, so by itself it may only bring a release whose two schemas are those of the data
as it is now, `data` in FILE. For any other: make a copy of both assistants' data and try the way back, then write that one
version into `released`. After the switch, write its schemas into `data` and take `released` out again.

It runs in the check openclaw-config, which the updater builds before it signs or installs anything.
"""

import json
from pathlib import Path
import re
import sys

NAMES = {"shared": "OPENCLAW_STATE_SCHEMA_VERSION", "assistant": "OPENCLAW_AGENT_SCHEMA_VERSION"}


def schemas(root):
    """The two schemas that a gateway brings, or None for one that is not there exactly once."""
    found = {kind: set() for kind in NAMES}
    for path in sorted(Path(root, "dist").rglob("*.*js")):
        text = path.read_text(errors="replace")
        for kind, name in NAMES.items():
            found[kind].update(int(n) for n in re.findall(rf"\b{name}\s*=\s*(\d+)\b", text))
    return {kind: values.pop() if len(values) == 1 else None for kind, values in found.items()}


def main():
    root, file = sys.argv[1:]
    known = json.loads(Path(file).read_text())
    try:
        version = json.loads(Path(root, "package.json").read_text())["version"]
    except (OSError, ValueError, KeyError, TypeError):
        version = None
    if not isinstance(version, str) or not version:
        raise SystemExit("OpenClaw's version cannot be read, so nobody can say whether it changes the stored data. It stays out.")
    now = schemas(root)
    says = f"shared {now['shared']}, each assistant {now['assistant']}"
    if None not in now.values() and now == known["data"]:
        print(f"OpenClaw {version} keeps the stored data as it is ({says})")
        return
    if known["released"] == version:
        print(f"OpenClaw {version} changes the stored data ({says}) and is released by name")
        return
    was = f"shared {known['data']['shared']}, each assistant {known['data']['assistant']}"
    raise SystemExit(
        f"OpenClaw {version} would change the assistants' stored data for good: its schemas are {says}, the data has {was}. "
        "It stays out until a copy is made, the way back is tried, and this version is written into `released` in "
        "modules/openclaw/_lib/openclaw-stored-data.json."
    )


if __name__ == "__main__":
    main()
