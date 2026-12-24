"""Usage: kernel-needs-check.py MODULES_DIR[:EXTRA_DIR...] "MODULE ..." [FIREWALL_SCRIPT ...]

An EXTRA_DIR holds modules that are built outside the kernel (extraModulePackages)."""

import re
import sys
from pathlib import Path

VERDICTS = {"ACCEPT", "DROP", "RETURN", "QUEUE"}
FAMILIES = {"iptables": ["ipt"], "ip6tables": ["ip6t"], "ip46tables": ["ipt", "ip6t"]}


def known(directory):
    """Names that modprobe finds: modules, built-in code and their aliases."""
    names = set()
    for listing in ("modules.order", "modules.builtin"):
        for line in Path(directory, listing).read_text().split():
            names.add(Path(line).name.split(".ko")[0])
    for line in Path(directory, "modules.alias").read_text().splitlines():
        if line.startswith("alias "):
            names.add(line.split()[1])
    for entry in Path(directory, "modules.builtin.modinfo").read_bytes().split(b"\0"):
        if b".alias=" in entry:
            names.add(entry.split(b".alias=", 1)[1].decode())
    return {name.replace("-", "_") for name in names}


def firewall_needs(text):
    """Yield (module alias, reason) for each match and target of a script."""
    for line in text.replace("\\\n", " ").splitlines():
        command = re.match(r"\s*(ip46tables|ip6tables|iptables)\s", line)
        if not command:
            continue
        wanted = set(re.findall(r"\s(?:-m|--match)\s+(\w+)", line))
        # iptables takes the match of the protocol for a port.
        if re.search(r"\s--[sd]ports?\s", line):
            wanted |= set(re.findall(r"\s-p\s+(tcp|udp)\b", line))
        targets = set(re.findall(r"\s(?:-j|--jump)\s+([A-Z][A-Z0-9_]+)\b", line)) - VERDICTS
        for name in wanted | targets:
            for family in FAMILIES[command[1]]:
                yield f"{family}_{name}", line.strip()


def main():
    directories, modules, *scripts = sys.argv[1:]
    directory, *extra = directories.split(":")
    names = known(directory)
    for path in extra:
        found = [file.name.split(".ko")[0] for file in Path(path).rglob("*.ko*")]
        assert found, f"no modules in {path}"
        names |= {name.replace("-", "_") for name in found}
    needs = {module: "modules-load.d" for module in modules.split()}
    for script in scripts:
        found = dict(firewall_needs(Path(script).read_text()))
        # An empty list means that this reader does not understand the script.
        assert found, f"no iptables match in {script}"
        needs.update(found)
    missing = {need: why for need, why in needs.items() if need.replace("-", "_") not in names}
    for need, why in sorted(missing.items()):
        print(f"the kernel has no {need}: {why}", file=sys.stderr)
    print(f"{len(needs)} needs, {len(missing)} missing")
    sys.exit(bool(missing))


main()
