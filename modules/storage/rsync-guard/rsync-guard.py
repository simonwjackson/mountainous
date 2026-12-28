"""rsync, with one refusal: no --delete into /, a home folder, or a folder of a
home that only holds other things, such as ~/code or ~/.config.

The real rsync does everything else. A delete there removes all that the
source does not have, which is what an empty variable or a missing slash in a
script asks for by accident. The last argument is looked at as the file system
sees it, so `~/code/`, `/home/../home/x`, a symlink and `.` are all the same.
"""

import os
import pwd
import stat
import sys

REAL = "@rsync@"

# Options that take their value as the next argument. Without them the value
# of a trailing option would be taken for the destination.
SHORT_WITH_VALUE = set("BTfeM@")
LONG_WITH_VALUE = set(
    """
    address backup-dir block-size bwlimit cc checksum-choice checksum-seed
    chmod chown compare-dest compress-choice compress-level config contimeout
    copy-as copy-dest debug dparam early-input exclude exclude-from files-from
    filter groupmap iconv include include-from info link-dest log-file
    log-file-format log-format max-alloc max-delete max-size min-size
    modify-window only-write-batch out-format outbuf partial-dir password-file
    port protocol read-batch remote-option rsh rsync-path skip-compress sockopts
    stderr stop-after stop-at suffix temp-dir time-limit timeout usermap
    write-batch zc zl
    """.split()
)


# Below a home: folders that hold many things of their own. An empty variable at
# the end of a path, `~/code/sandbox/$T/`, lands in one of them.
SHELVES = """
    code code/sandbox code/github code/github/simonwjackson code/azure build .cache .cache/clones
    .config .local .local/bin .local/share .local/share/clones .local/state .ssh .agents .agents/skills .pi .pi/packages
    .local/share/forgerie .local/share/forgerie-rs .local/share/forgerie-rs/workspaces
    .local/share/forgerie-rs/scratch .local/share/forgerie-rs/sessions .local/share/forgerie-rs/attachments
""".split()


def parse(args):
    """(deletes, serves, sends, positional arguments)."""
    deletes = serves = sends = False
    dry = False
    paths = []
    rest = iter(args)
    for arg in rest:
        if arg == "--":
            paths.extend(rest)
        elif arg.startswith("--"):
            name, equals, _ = arg[2:].partition("=")
            if name == "del" or name.startswith("delete"):
                deletes = True
            elif name in ("no-del", "no-delete"):
                deletes = False
            elif name == "server":
                serves = True
            elif name == "sender":
                sends = True
            elif name == "dry-run":
                dry = True
            elif name in LONG_WITH_VALUE and not equals and not serves:
                next(rest, None)
        elif arg.startswith("-") and arg != "-":
            for at, letter in enumerate(arg[1:], 2):
                # A server's letters after `e` are its protocol, not options.
                if letter == "e" and serves:
                    break
                if letter == "n":
                    dry = True
                if letter in SHORT_WITH_VALUE:
                    if at == len(arg) and not serves:
                        next(rest, None)
                    break
        else:
            paths.append(arg)
    return deletes and not dry, serves, sends, paths


def homes():
    found = {"/root", os.environ.get("HOME") or "/root"}
    # Accounts of people, and of agents, whose home is in /var/lib. A service may have `/` or /var/empty as its home.
    found.update(p.pw_dir for p in pwd.getpwall() if p.pw_uid >= 1000 and p.pw_dir not in ("", "/", "/var/empty"))
    try:
        found.update(e.path for e in os.scandir("/home"))
    except OSError:
        pass
    return found


def same(a, b):
    try:
        one, two = os.stat(a), os.stat(b)
    except OSError:
        return False
    return stat.S_ISDIR(one.st_mode) and (one.st_dev, one.st_ino) == (two.st_dev, two.st_ino)


def local_refusal(path):
    """What a local destination is, when a delete there is refused."""
    real = os.path.realpath(path or ".")
    for home in sorted(homes()):
        real_home = os.path.realpath(home)
        shelves = (("which holds many things", f"{home}/{shelf}") for shelf in SHELVES)
        for name, folder in (("a home folder", home), *shelves):
            real_folder = os.path.realpath(folder)
            if real == real_folder or same(real, folder):
                return f"{real}, {name}"
        if (real_home + "/").startswith(real.rstrip("/") + "/"):
            return f"{real}, which holds {home}"
    if real in ("/", "/home"):
        return f"{real}, which holds every home folder"
    try:
        projects = [e.name for e in os.scandir(real) if os.path.exists(e.path + "/.git")]
    except OSError:
        projects = []
    if len(projects) > 1 and not os.path.exists(real + "/.git"):
        return f"{real}, which holds {len(projects)} projects"
    return None


def remote_refusal(path):
    """The same for a path on another machine, which only its text describes."""
    if path in ("", ".", "./"):
        return "the home folder there"
    parts = []
    home_relative = not path.startswith("/")
    for part in path.split("/"):
        if part == "..":
            if parts:
                parts.pop()
            elif home_relative:
                return "a folder above the home folder there"
        elif part not in ("", "."):
            parts.append(part)
    if home_relative:
        if parts and (parts[0].startswith("~") or parts[0] in ("$HOME", "${HOME}")):
            parts = parts[1:]
        if not parts:
            return "the home folder there"
        return f"~/{'/'.join(parts)} there, which holds many things" if "/".join(parts) in SHELVES else None
    below = parts[1:] if parts[:1] == ["root"] else parts[2:]
    if len(parts) < 2 and parts in ([], ["home"], ["root"]):
        return "/" + "/".join(parts) + " there"
    if parts[0] in ("home", "root") and (not below or "/".join(below) in SHELVES):
        return "/" + "/".join(parts) + " there"
    return None


def refusal(args):
    deletes, serves, sends, paths = parse(args)
    # `-slogDtpre.iLsfx`: the letters before `e` are options, and `s` says that
    # the rest, --delete and the folder too, comes later over the connection.
    hidden = any(a[:1] == "-" and a[:2] != "--" and "s" in a.split("e")[0] for a in args)
    if serves and not sends and hidden:
        return "a folder that the sender does not name in time (rsync -s, --secluded-args): send without -s"
    if not deletes or sends:
        return None
    if serves:
        # `rsync --server ... . DEST`: another machine writes here.
        targets = paths[1:] if paths[:1] == ["."] else paths
        return next(filter(None, (local_refusal(os.path.expanduser(p)) for p in targets or ["."])), None)
    if len(paths) < 2:
        return None  # it lists the source, or fails by itself
    target = paths[-1]
    if target.startswith("rsync://"):
        return None
    host, colon, path = target.partition(":")
    if colon and "/" not in host:
        return None if path.startswith(":") else remote_refusal(path)
    return local_refusal(target)


def main():
    args = sys.argv[1:]
    why = refusal(args)
    if why:
        sys.stderr.write(
            f"rsync: refused: --delete into {why}. It would delete everything that the source does not have.\n"
            "Name the one folder to make equal, for example ~/code/project/, or leave --delete out.\n"
            "To see what a delete would do: add --dry-run.\n"
        )
        return 4  # rsync's code for "requested action not supported"
    os.execv(REAL, ["rsync", *args])


if __name__ == "__main__":
    sys.exit(main())
