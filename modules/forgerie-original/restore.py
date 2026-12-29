#!/usr/bin/env python3
"""restore.py LEAVE-OUT TO [--count]: what the original Forgerie needs, out of the lean copy of the old zao, below TO.

As root on aka, where the copy's key, list of names and get.py lie. LEAVE-OUT: folders below the home that do not come back, one a line,
with a / at the end. First the data, settings and keys; then the projects that projects.json names, without their worktrees. --count writes nothing and says how
many files and chats it would bring. Run it again only with another TO: get.py never writes over a file."""
import json, os, shutil, sqlite3, subprocess, sys

KEYS = os.environ.get("LEAN_KEYS", "/root/keys")
NAMES = os.environ.get("LEAN_NAMES", KEYS + "/zao-lean-20261228.names")
HOME = b"/home/simonwjackson/"
DATA = b".local/share/forgerie/"
FIRST = [DATA, b".config/forgerie/", b".agents/", b".pi/packages/", b".pi/patches/", b".azure/", b".config/git/", b".config/gh/", b".ssh/"]
# The master key lies locked elsewhere, and who may sign in is the configuration's to say.
NEVER = [b".ssh/id_ed25519", b".ssh/authorized_keys", b".ssh/config"]


def below(folder):
    return "path>=? and path<?", (HOME + folder, HOME + folder[:-1] + b"0")


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    out = [l.strip().encode() for l in open(sys.argv[1]) if l.strip()]
    if any(not o.endswith(b"/") or o.startswith(b"/") for o in out):
        sys.exit("a folder to leave out is below the home, with a / at its end")
    to, count = sys.argv[2], "--count" in sys.argv
    list_ = sqlite3.connect(f"file:{NAMES}?mode=ro", uri=True)

    def number(folder, end=""):
        where, args = below(folder)
        n = list_.execute(f"select count(*) from names where {where} and path like ?", (*args, "%" + end)).fetchone()[0]
        return n - sum(number(o, end) for o in out if o.startswith(folder) and o != folder)

    for folder in (DATA + b"agent/sessions/", DATA + b"archived-sessions/"):
        print(folder.decode(), number(folder, ".jsonl"), "chats and sub-chats")
    if count:
        for folder in FIRST:
            print(folder.decode(), number(folder), "files")
        return
    os.makedirs(to)
    # get.py brings whole folders; so it gets a list of names in which the rest is missing.
    mine = to + "/names"
    shutil.copyfile(NAMES, mine)
    db = sqlite3.connect(mine)
    for folder in out:
        where, args = below(folder)
        db.execute(f"delete from names where {where}", args)
    for name in NEVER:
        db.execute("delete from names where substr(path,1,?)=?", (len(HOME + name), HOME + name))
    db.commit()

    def get(folder):
        print("==", folder.decode(), flush=True)
        done = subprocess.run([sys.executable, KEYS + "/get.py", os.fsdecode(HOME + folder), to + "/files"], env={**os.environ, "LEAN_NAMES": mine})
        return done.returncode

    bad = [f for f in FIRST if get(f)]
    projects = json.load(open(f"{to}/files{os.fsdecode(HOME + DATA)}projects.json"))["projects"]
    for path in sorted({os.fsencode(p["path"]) for p in projects}):
        if not path.startswith(HOME + b"code/"):
            continue
        folder = path[len(HOME):] + b"/"
        # A project inside another one came with it.
        if os.path.isdir(to.encode() + b"/files" + path):
            continue
        for trees in (b".worktree/", b".worktrees/"):
            where, args = below(folder + trees)
            db.execute(f"delete from names where {where}", args)
        db.commit()
        if get(folder):
            bad.append(folder)
    db.close()
    os.remove(mine)
    print("not whole, or not in the copy:", [b.decode() for b in bad] if bad else "nothing")


if __name__ == "__main__":
    main()
