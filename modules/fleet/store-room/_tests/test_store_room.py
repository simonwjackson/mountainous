"""store-room.py on made-up garbage, and on what Fuji had on record when it cleaned without end: test_store_room.py STORE-ROOM.PY FUJI.JSON"""

import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile

GIB = 1024**3
HOUR, DAY = 3600, 86400
spec = importlib.util.spec_from_file_location("store_room", sys.argv[1])
room = importlib.util.module_from_spec(spec)
spec.loader.exec_module(room)
fuji = json.loads(Path(sys.argv[2]).read_text())
floor = 20 * GIB

# What it reckoned with until then: everything that came onto the disk. On the 28th the chats and the code moved there.
disk = [(b[0], max(0, b[1] - a[1])) for a, b in zip(fuji["record"], fuji["record"][1:])]
assert floor + room.growth([(at, more, more, 0) for at, more in disk], HOUR, room.stored) > 84 * GIB
free = fuji["size"] - fuji["record"][-1][1]
assert free > 51 * GIB

# The same record, as this version finds it: it says nothing of the store, so the stand-ins hold, and 60 GiB free start nothing.
assert room.steps(fuji["record"]) == []
S, M = room.stored, room.stored_metadata
low = room.marks(fuji["size"], floor, [])[2]
assert 29 * GIB < low < 30 * GIB < free, low / GIB

# And with the size that the store had at each look, as its database told on the 29th.
rows = [[*row, store] for row, store in zip(fuji["record"], fuji["store"])]
added = room.steps(rows)
found = room.marks(fuji["size"], floor, added)
print("fuji: floor, young, low, high in GiB:", [round(x / GIB, 1) for x in found])
assert found[0] == floor < found[1] <= found[2] < 26 * GIB and found[3] < free
# The metadata of what moved in is not the store's either.
moved = [step for step in added if step[0] <= rows[0][0] + HOUR]
came, share = [room.growth(moved, HOUR, of) / GIB for of in (lambda disk, store, metadata: metadata, M)]
print("fuji: GiB of metadata in the hour of the move, and the store's:", round(came, 2), round(share, 2))
assert came > 1 and share < 0.1

# A build fills its folder first. That goes in the step in which the output, 4 GiB, comes into the store.
build = [[0, 50 * GIB, None, 30 * GIB], [600, 70 * GIB, None, 30 * GIB], [1200, 54 * GIB, None, 34 * GIB]]
assert room.growth(room.steps(build), HOUR, S) == 4 * GIB

# One day that filled the store itself is no usual day, but the hour after such a one still fits above `low`.
days = [
    (d * DAY + h * HOUR, *[(2 if d != 3 else 30 if h == 5 else 0) * GIB] * 2, 0) for d in range(8) for h in range(24)
]
assert room.usual(days, S) == 2 * GIB
assert [round(x / GIB) for x in room.marks(200 * GIB, 0, days)] == [20, 25, 50, 100]


class Disk:
    """A disk of 200 GiB. `store`: path -> [hours old, GiB, paths that need it]; all of it garbage."""

    def __init__(self, folder, used, low=None):
        self.dir, self.used, self.store, self.looks = Path(folder), used, {}, 0
        self.pauses, self.takes = [], 0  # takes: how many seconds Nix needs for a batch
        self.clock = 1_800_000_000.0
        if low:  # a store that took so much in one hour of an otherwise quiet week
            begin = self.clock - 7 * DAY
            rows, total = [], 0
            for h in range(7 * 24):
                total += (low - 20) * GIB if h == 30 else GIB
                rows.append([begin + h * HOUR, total, None, total])
            (self.dir / "record.json").write_text(json.dumps(rows))

    def add(self, name, hours, size, by=()):
        path = str(self.dir / name)
        Path(path).touch()
        self.store[path] = [self.clock - hours * HOUR, size, [str(self.dir / b) for b in by]]

    def free(self):
        return 200 - self.used - sum(size for _, size, _ in self.store.values())

    def garbage(self, now, locks, dry_run=False):
        self.looks += 1
        age = {p: at for p, (at, _, _) in self.store.items()}
        order = sorted(age, key=age.get)
        sizes = {p: size * GIB for p, (_, size, _) in self.store.items()}
        by = {p: needed for p, (_, _, needed) in self.store.items() if needed}
        return [p for p in order if age[p] < now - DAY], [p for p in order if age[p] >= now - DAY], age, sizes, set(), by

    def wait(self, seconds):
        self.pauses.append(seconds)
        self.clock += seconds

    def delete(self, batch):
        self.clock += self.takes
        for path in batch:
            os.unlink(path)
            del self.store[path]

    def run(self, *more):
        (self.dir / "disk").write_text(f"{200 * GIB} {round(self.free() * GIB)}")
        delete = lambda batch: (self.delete(batch), (self.dir / "disk").write_text(f"{200 * GIB} {round(self.free() * GIB)}"))
        room.garbage, room.delete = self.garbage, delete
        room.root_shells, room.rooted_shells, room.store_size = lambda now: 0, lambda: [], lambda: None
        room.time = type("Clock", (), {"time": lambda: self.clock, "monotonic": lambda: self.clock, "sleep": self.wait})
        sys.argv = ["store-room", "--state", str(self.dir / "record.json"), "--disk", f"cat {self.dir}/disk", *more]
        with contextlib.redirect_stdout(io.StringIO()) as out:
            code = room.main()
        self.clock += 600
        return code, out.getvalue()

    def there(self):
        return sorted(os.path.basename(p) for p in self.store)


def case(text):
    print("case:", text)
    return tempfile.TemporaryDirectory()


with case("`low` is higher than garbage reaches: the old goes, today's stays, and the next looks do not even ask Nix") as folder:
    d = Disk(folder, 140, low=70)
    d.add("old", 30, 2)
    for n in range(8):
        d.add(f"today{n}", 3 - n / 10, 1)
    assert d.free() == 50 and d.run()[0] == 0
    assert d.there() == [f"today{n}" for n in range(8)] and d.looks == 1
    for _ in range(30):
        code, out = d.run()
        assert code == 0 and "nothing old was left" in out, out
    assert d.looks == 1 and len(d.there()) == 8
    d.clock += 6 * HOUR
    d.run()
    assert d.looks == 2
    # Below `young`, 25, the rest is over, and today's goes until a second such hour fits.
    d.used += 28
    assert d.free() == 24 and d.run()[0] == 0
    assert d.looks == 3 and d.free() == 30, d.free()

with case("what was taken today and is back stays, with what it needs; below the floor it goes") as folder:
    d = Disk(folder, 170)
    d.add("tool", 2, 1, by=["shell"])
    d.add("shell", 2, 1)
    print(d.run()[1])
    assert d.there() == []
    d.add("tool", 1, 1, by=["shell"])
    d.add("shell", 1, 1)
    d.add("new", 1, 1)
    d.used = 176
    code, out = d.run()
    assert d.there() == ["shell", "tool"] and "they stay" in out, out
    d.used = 179.5
    code, out = d.run()
    assert d.there() == [] and "below the floor" in out, out
    d.clock += DAY + HOUR
    d.used = 172
    d.add("shell", 1, 1)
    d.run()
    assert d.there() == [], "a day later it is garbage like any other"

with case("the time is over: it ends, takes nothing more and does not rest") as folder:
    d = Disk(folder, 170)
    d.add("old", 30, 5)
    code, out = d.run("--minutes", "-1")
    assert code == 0 and d.there() == ["old"] and "the next run goes on" in out, out
    d.run()
    assert d.there() == []
    d.add("old", 30, 1)
    d.used = 185
    code, out = d.run("--minutes", "-1")
    assert code == 1 and d.there() == ["old"] and "less than the floor is free" in out, "below the floor somebody has to know"

with case("it pauses for as long as a batch took, a minute at most, and not when the disk is short") as folder:
    d = Disk(folder, 150, low=70)
    for n in range(4):
        d.add(f"old{n}", 40 - n, 3)
    d.takes = 7
    d.run("--urgent", f"touch {folder}/urgent")
    assert d.there() == [] and d.pauses == [0, 7, 7, 7] and not os.path.exists(f"{folder}/urgent"), d.pauses
    d.clock += 7 * HOUR
    for n in range(4):
        d.add(f"old{n}", 40 - n, 3)
    d.used, d.pauses, d.takes = 172, [], 90
    d.run("--urgent", f"touch {folder}/urgent")
    # 16 are free, then 19, 22, 25: from `young` on it pauses again.
    assert d.pauses == [0, 0, 0, 60] and os.path.exists(f"{folder}/urgent"), d.pauses

with case("somebody fills the disk during a run: it asks for the full weight then, not only at its start") as folder:
    d = Disk(folder, 150, low=70)
    for n in range(4):
        d.add(f"old{n}", 40 - n, 3)
    delete, d.takes = d.delete, 1

    def fill(batch):
        delete(batch)
        if len(d.store) == 2:
            d.used += 25  # from 44 GiB free to 19

    d.delete = fill
    assert d.free() == 38
    d.run("--urgent", f"echo x >> {folder}/urgent")
    # After the second batch 19 are free, then 22, and 25 are `young`.
    assert Path(folder, "urgent").read_text().split() == ["x"] * 2 and d.free() == 25, d.free()

with case("a dry run writes nothing") as folder:
    d = Disk(folder, 175)
    d.add("old", 30, 5)
    d.run("--dry-run")
    assert d.there() == ["old"] and sorted(os.listdir(folder)) == ["disk", "old"], os.listdir(folder)
with case("Fuji starts at 45 GB and leaves today's garbage at or above 20 GiB") as folder:
    thresholds = ("--old-start-bytes", "45000000000", "--young-start-bytes", str(20 * GIB))
    d = Disk(folder, 154)
    d.add("old", 48, 2)
    d.add("today", 2, 2)
    assert d.free() == 42 and d.run(*thresholds)[0] == 0
    assert d.there() == ["old", "today"]
    d.used += 1  # 41 GiB is below 45 GB; 42 GiB was above it.
    assert d.run(*thresholds)[0] == 0 and d.there() == ["today"]
    d.used = 178
    assert d.free() == 20 and d.run(*thresholds)[0] == 0 and d.there() == ["today"]
    d.used += 1
    assert d.free() == 19 and d.run(*thresholds)[0] == 0 and d.there() == []

print("all good")
