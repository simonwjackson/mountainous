"""Compare the Perpetua device tree of the tablet with the port's DTB.

Usage: compare-dtb.py PORT.dtb PERPETUA.dtb ALLOWED

The port's DTB is the only one that has run on the hardware. This fails when
the Perpetua tree describes a voltage outside the port's range, and when any
other property or node differs without a reason in ALLOWED.

ALLOWED has one difference per line: PATTERN | REASON. PATTERN matches
"PATH" for a node or "PATH:PROPERTY" for a property, with * and ?. A phandle
is compared by the node that it names, because each tree numbers its own.

"OLD => NEW | REASON" gives a node of the port, with all below it, the path that it
has in the Perpetua tree. The two are then compared as one node, voltages too.
"""

import fnmatch
import struct
import sys

VOLTAGE = ("regulator-min-microvolt", "regulator-max-microvolt")

# Properties that hold phandles, and the property of the named node that says
# how many cells follow each one. None: no cells follow.
PHANDLES = {
    "clocks": "#clock-cells", "assigned-clocks": "#clock-cells", "assigned-clock-parents": "#clock-cells",
    "resets": "#reset-cells", "power-domains": "#power-domain-cells", "phys": "#phy-cells",
    "iommus": "#iommu-cells", "interconnects": "#interconnect-cells", "dmas": "#dma-cells",
    "mboxes": "#mbox-cells", "interrupts-extended": "#interrupt-cells", "sound-dai": "#sound-dai-cells",
    "io-channels": "#io-channel-cells", "thermal-sensors": "#thermal-sensor-cells",
    "cooling-device": "#cooling-cells", "qcom,smem-states": "#qcom,smem-state-cells",
    "hwlocks": "#hwlock-cells", "gpio-ranges": 3, "qcom,freq-domain": "#freq-domain-cells",
    "nvmem-cells": "#nvmem-cell-cells", "qcom,bcm-voters": None, "remote-endpoint": None,
    "interrupt-parent": None, "operating-points-v2": None, "memory-region": None, "required-opps": None,
    "next-level-cache": None, "cpu-idle-states": None, "domain-idle-states": None, "cpu": None,
    "qcom,qmp": None, "qcom,gmu": None, "qcom,ice": None, "qcom,rproc": None, "sram": None, "trip": None,
    "tcpm-power-supply": None, "monitored-battery": None, "displayport": None, "booster": None, "power-supplies": None,
    "usb-role-switch": None, "lens-focus": None, "qcom,dload-mode": 1, "qcom,halt-regs": 1,
    "msi-parent": 1, "wakeup-parent": None, "assigned-clock-rates": "raw", "qcom,pas-id": "raw",
}


class Tree:
    def __init__(self, path):
        data = open(path, "rb").read()
        magic, _, struct_off, strings_off, _, version = struct.unpack_from(">6I", data)
        assert magic == 0xD00DFEED and version >= 16, f"{path} is not a DTB"
        self.nodes, stack, at = {}, [], struct_off
        while True:
            (token,) = struct.unpack_from(">I", data, at)
            at += 4
            if token == 1:
                end = data.index(b"\0", at)
                stack.append(data[at:end].decode())
                at = (end + 4) & ~3
                self.nodes["/".join(stack) or "/"] = {}
            elif token == 2:
                stack.pop()
            elif token == 3:
                size, name = struct.unpack_from(">2I", data, at)
                end = data.index(b"\0", strings_off + name)
                name = data[strings_off + name : end].decode()
                self.nodes["/".join(stack) or "/"][name] = data[at + 8 : at + 8 + size]
                at = (at + 8 + size + 3) & ~3
            elif token == 9:
                break
        self.handles = {p["phandle"]: n for n, p in self.nodes.items() if "phandle" in p}

    def rename(self, old, new):
        def moved(path):
            return new + path[len(old) :] if path == old or path.startswith(old + "/") else path

        count = len([path for path in self.nodes if moved(path) != path])
        self.nodes = {moved(path): props for path, props in self.nodes.items()}
        self.handles = {handle: moved(path) for handle, path in self.handles.items()}
        return count

    def value(self, path, name):
        """The value. In a phandle property each phandle becomes its node."""
        raw = self.nodes[path][name]
        kind = "raw"
        if name in PHANDLES:
            kind = PHANDLES[name]
        elif name.endswith("-supply") or (name.startswith("pinctrl-") and name != "pinctrl-names"):
            kind = None
        elif name.endswith("-gpios") or name in ("gpios", "gpio"):
            kind = "#gpio-cells"
        if kind == "raw" or len(raw) % 4:
            return raw
        cells, out = [raw[i : i + 4] for i in range(0, len(raw), 4)], []
        while cells:
            handle = cells.pop(0)
            target = self.handles.get(handle)
            if target is None:
                if int.from_bytes(handle, "big"):
                    sys.exit(f"{path}:{name}: {handle.hex()} names no node")
                out.append(handle)
                continue
            out.append(target)
            count = kind or 0
            if isinstance(kind, str):
                count = int.from_bytes(self.nodes[target].get(kind, b""), "big")
            out += cells[:count]
            del cells[:count]
        return tuple(out)


def show(value):
    if value is None:
        return "-"
    if isinstance(value, tuple):
        return "<" + " ".join(c if isinstance(c, str) else hex(int.from_bytes(c, "big")) for c in value) + ">"
    if value and value[-1] == 0 and all(32 <= b < 127 or b == 0 for b in value) and value[0]:
        return repr(value[:-1].decode().split("\0"))[1:-1]
    return "<" + " ".join(hex(int.from_bytes(value[i : i + 4], "big")) for i in range(0, len(value), 4)) + ">"


def microvolt(props, name):
    return int.from_bytes(props[name], "big") if name in props else None


def main():
    port, new = Tree(sys.argv[1]), Tree(sys.argv[2])
    rules, problems, explained, rails = [], [], [], 0
    for line in open(sys.argv[3]):
        if line.strip() and not line.startswith("#"):
            pattern, reason = (part.strip() for part in line.split("|", 1))
            if " => " in pattern:
                old, now = pattern.split(" => ")
                if now not in new.nodes or not port.rename(old, now):
                    problems.append(f"unused rename: {pattern}")
                continue
            rules.append([pattern, reason, 0])

    def differ(key, text):
        for rule in rules:
            if fnmatch.fnmatchcase(key, rule[0]):
                rule[2] += 1
                explained.append((key, text, rule[1]))
                return
        problems.append(f"{key}: {text}")

    # No rule can excuse a voltage.
    for path, props in new.nodes.items():
        if not any(name in props for name in VOLTAGE):
            continue
        rails += 1
        low, high = (microvolt(props, name) for name in VOLTAGE)
        old = port.nodes.get(path)
        if old is None:
            problems.append(f"{path}: the port has no regulator here")
            continue
        old_low, old_high = (microvolt(old, name) for name in VOLTAGE)
        if None in (low, high, old_low, old_high) or not old_low <= low <= high <= old_high:
            problems.append(f"{path}: {low}..{high} uV, but the port has {old_low}..{old_high} uV")

    ignored = ("/__symbols__", "/__fixups__", "/__local_fixups__")
    for path in sorted(set(port.nodes) | set(new.nodes)):
        if path.startswith(ignored):
            continue
        parent = path.rsplit("/", 1)[0]
        if path not in new.nodes or path not in port.nodes:
            other = new if path not in new.nodes else port
            if path != "/" and parent and parent not in other.nodes:
                continue  # Its parent is reported.
            differ(path, "only in the port" if path not in new.nodes else "only in Perpetua")
            continue
        for name in sorted(set(port.nodes[path]) | set(new.nodes[path])):
            if name in ("phandle", "linux,phandle"):
                continue
            old = port.value(path, name) if name in port.nodes[path] else None
            now = new.value(path, name) if name in new.nodes[path] else None
            if old != now:
                differ(f"{path}:{name}", f"{show(old)} -> {show(now)}")

    for key, text, reason in explained:
        print(f"{key}\n    {text[:400]}\n    why: {reason}")
    for pattern, _, used in rules:
        if not used:
            problems.append(f"unused rule: {pattern}")
    print(f"{rails} regulators with a voltage, all inside the port's ranges" if not problems else "")
    for problem in problems:
        print(f"PROBLEM {problem[:600]}")
    sys.exit(bool(problems))


main()
