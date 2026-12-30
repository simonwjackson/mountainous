# Room on the disk of machines whose Nix store grows

Decided 2026-12-26. Code: `modules/fleet/store-room/`. Test:
`checks.x86_64-linux.store-room-vm`. Hosts: Fuji, Yari, Yakushi, Myoko.

## Problem

Fuji's store took 51 GB (unpacked) in half a day, and 41 GB of the store was
garbage. Nix cleaned below 15 GiB free, but the snapshots of /home delete their
oldest below 20 GiB. So the way back would have shrunk before any garbage went.
Yari's store was never cleaned, and Yakushi's by the week.

## Decision

**The store gives way first, by need, the oldest first** (`store-room.py`, every
10 minutes). Its values follow from the disk and from what the store added to it
in the last 14 days:

| | Value |
|---|---|
| floor | a tenth of the disk, or what others on it count on when that is more (Fuji: `minFreeGiB` of the snapshots) |
| young | the floor plus the busiest hour of a usual day, at least a fortieth of the disk: below it, today's garbage goes too |
| low | the floor plus the most that came in one hour: below it, the clean-up starts |
| high | low plus the most that came in one day, at most half of the disk: there it stops |

The values move with the growth. Each look writes them, in bytes, to
`/var/lib/store-room/marks.json`, which every user can read. What else cleans on
the same disk begins above `low`; otherwise the store gives way in its place.

Rooted paths and paths in use never go. A path is as young as the youngest path
that needs it. Garbage of the last day goes last, only below `young`, and until a
second such hour fits: at the floor the snapshots begin to go. On 2026-12-26, 29.9
of the 31.6 GiB of garbage on Fuji was younger than a day.

**Only the store's own growth counts** (since 2026-12-29): of an hour or a day the
smaller of what came onto the disk and what came into the store. Not of each look: a
build fills its folder first, which goes as the output comes into the store. On 2026-12-28 Fuji's chats and code
moved onto the fresh disk, 64 GB within an hour. `low` then stood at 84 GiB with 51
free and nothing old left. So one run took today's garbage from 3:05 PM until
somebody stopped it, every command made it again, and the copy of uncommitted work
timed out. Therefore also:

- When nothing old is left below `low`, the next looks do nothing for six hours, or
  until less than `young` is free.
- What was taken and is back within a day stays. Below the floor it goes again:
  otherwise the snapshots would go in its place.
- A run ends after 20 minutes, between two batches, and the next goes on. systemd
  ends one that hangs after 45. When less than the floor is free by then, it fails,
  and Beszel tells Simon.
- Cleaning runs in `housekeeping.slice` and the nightly copies in `copies.slice`,
  both at the root (`modules/fleet/_lib/background-slices.nix`): a unit's own idle
  policy or weight says nothing against `user.slice`.
- Cleaning has a low weight (20), never an idle one. While Nix deletes, a command
  that adds a path waits for an answer from the process that deletes; one that
  starves would stop everybody. Below `young` it has a full weight. Else it pauses
  after each batch for as long as the batch took, a minute at most, and then nobody
  holds the lock.
- A switch leaves a run alone (`restartIfChanged = false`), of the copies too: it
  would stop it and wait for the next one, longer than `fleet switch` waits.

Nix's own `min-free` and `max-free` alone do not do this. They take garbage in
the order of the folder, so today's tools before last month's, and where
something else fills the disk, each `nix` command would start another full
clean-up. They stay as the last defence, at 8 and 12 GiB.

**Dev shells of the last week keep a root** in
`/nix/var/nix/gcroots/dev-shells`. Nix does not say when a path was last used, so
the week counts from the day the shell was made. A shell in daily use can
therefore go once a week, when room is short; its next use fetches it again.

**Copies of project folders go first.** `nix develop` and `nix build` copy a
project's folder into the store whenever it has changed, called `source`. On
2026-12-27 360 of them were 8.6 of the 10.4 million files in Yakushi's store, and
its btrfs had no room for metadata: nothing could be written. An input of a flake
is called `source` too, but some `flake.lock` in the store names its hash. When
room is short, copies older than a day go before all other old garbage, and
younger ones before all other young garbage (most of Yakushi's were younger).

The locks that name the inputs lie in the copies themselves. So their hashes are
written to `/var/lib/store-room/locks.json` before anything goes, and count for 14
days after the last copy that had them. What has a deriver or a signature is a
download, not a copy.

Without need they stay. Machines without this clean-up have `nix-gc` once a week,
which takes them with all other garbage.

**Metadata has marks of its own**, made as those for bytes: the floor is what the
watch (`modules/storage/health/btrfs-room.py`) calls fine, `low` and `high` add
the most that came in an hour and in a day. When it is short, the watch first
puts half-empty data chunks together, which deletes nothing. It does so by itself
too, at most once an hour, when the disk has no room for two more chunks of
metadata, looks every ten minutes, and stops with room for three. The launcher
takes no builds below 0.5 GiB of that room and opens again above 1; with
chunks of 1 GiB a repair is due from 2 down and ends above 3. It fails only when that did not help, and Beszel then tells Simon:
`mountainous.beszel.alarm` is on for all that build or serve.

**Shells are the last thing before the snapshots.** When all garbage is gone and
less than `young` is free, shells lose their roots, the oldest first and one at a
time, until `young` is free. That includes shells that other tools keep with `nix
develop --profile` or direnv: on 2026-12-26 those of two tools were up to three
days old. A shell that a process was started in stays. Systems, packages and all other
roots are never touched. The tool's link stays in its folder and points to
nothing.

## Costs

- `nix-shell -p`, `nix shell` and `nix run` leave no shell file, so they keep
  nothing beyond the day.
- A shell that was loaded into a running shell, as direnv does, counts as unused
  while nothing runs in it. It loses its tools and fetches them at the next use.
- The age of another tool's shell is that of its link, which the tool writes once.
  Nothing on the disk says when it was last used (`noatime`).
- While something else fills the disk, shells between two commands go every ten
  minutes and are fetched again.
- A burst of more than `low` minus the floor between two looks can still reach
  the snapshots.
- For a day after a change of the record's form (2026-12-29), a twentieth and a
  tenth of the disk stand in for the growth.
- Garbage that turns old while the looks rest goes up to six hours later.
- While everybody works, cleaning is slow, and a command that adds a path waits
  longer for its answer. The VM test measures how long.
- Putting chunks together moves data while builds run, with a rest of 15 seconds
  between two steps, and it cannot help where the data itself fills the disk. On a
  disk with the scheduler `none`, as Fuji has, idle priority does nothing.
- An input that no lock in the store has named for 14 days counts as a copy. It is
  fetched again.
- The first look reads every source copy once: 126 s on Aka with 5,700, later 42.
- An alarm for failed services that was taken away by hand in Beszel's page comes
  back with the next start of the hub.
- Beszel tells of the first failed service of a machine. While one is failed, a
  second one is not told.
- Where something else fills the disk, no clean-up helps. The service then
  fails, which shows in `systemctl --failed`.
- A switch restarts `nix-daemon`. Commands and builds that run go on: systemd
  ends only the main process, and the socket stays open for new ones. A command
  that connects in the very instant can fail (one of about 270 in two test runs
  with five restarts each, none in the others or on Fuji's switch); nothing was begun then.
