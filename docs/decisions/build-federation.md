# Build federation and memory guard

Decided 2026-10-22. Code: `modules/fleet/builds/build-federation.nix`,
`modules/fleet/builds/nix-builder-gate.py`, `modules/fleet/memory-guard.nix`. Test:
`modules/fleet/builds/_tests/build-federation-vm.nix`.

## Problem

Zao locked up when many builds or one large evaluation ran: `nix flake check`
reached 14.8 GiB RAM plus 9.1 GiB zram before the kernel killed it, and SSH
was unusable until then. Meanwhile Unzen (62 GiB) and Aka sat idle, and only
Zao sent work anywhere (to Fuji and Yari, by a hand-written list).

## Decision

**Memory guard, every host.** sshd (64M) and tailscaled (256M) keep their
memory, and `system.slice` reserves 512M so those reserves work. No
`OOMScoreAdjust`: every SSH login is a child of sshd or tailscaled and would
inherit it. systemd-oomd watches `system.slice` (80% pressure for 30 s) and,
except on desktops, the user slices. nix-daemon has `MemoryHigh` 75% and
`MemoryMax` 85% (lower on builders), and builds unpack in
`/nix/var/nix/builds`, not the tmpfs `/tmp`. `checks.baseline` enforces it.

Desktops keep oomd off their user slices: Hyprland and every terminal it
starts share one session scope, so oomd would end the whole session.

**Federation.** A host file declares `fleet.builders.<name>` and
`fleet.hostKeys.<name>`. Every client gets one `nix.buildMachines` entry per
other builder and signs in with its own SSH host key; every builder lets
those keys run `nix-builder-gate serve` and nothing else, at idle CPU and IO
priority. Nix does the scheduling: per derivation it picks the fitting builder
with the lowest running jobs / speedFactor (from its own jobs only), builds
locally when all are full, and after a failed connection skips that builder
for the rest of that `nix build` (Nix 2.34.1, `build-remote.cc`).

| Builder | speedFactor | Notes |
|---|---|---|
| aka | 4 | 3 jobs, MemoryMax 60%; games run in user slices, oomd off there |
| aka, aarch64 | 1 | 2 jobs of its own, under QEMU: the only ARM builder |
| zao | 2 | 4 jobs. `rests` since 2026-12-27: nobody lists it and it accepts no build key, until its new installation takes builds (`docs/operations/zao.md`). Before, the old one refused every build for want of the others' keys, and shut Fuji out for seconds after each |
| myoko | 1 | 2 jobs, MemoryMax 50%, behind Simon's desktop; gate `home` |

Fuji and Yari stopped building on 2026-12-25 (Simon): Fuji serves the chats,
Yari serves Matrix and OpenClaw. A build for ARM is emulated, so it takes many
times as long as it did there. `emulates` in a builder's entry gives each
emulated system an SSH alias of its own, because Nix counts job slots per host
name. Nix gives a job to a free builder before it gives a second one to Aka,
whatever the speedFactor; idle priority and the job counts keep Zao and Myoko
usable, not the order.

Rakku and Tate never build. Unzen builds nothing since 2026-12-24 (it overheated and froze while it built):
layer `send-builds` sets `max-jobs = 0` and sends every build away, on Fuji
and Yari too; `checks.no-builds` guards it. Ibuki is a Korri device; Korri locks
`max-jobs = 0` and `distributedBuilds = false`. Hiyori sends builds and never
builds (`max-jobs = 0`): a build with no builder reachable fails.

**Myoko's gate.** It accepts at home on mains power. Home means the default
route's gateway has a MAC in `fleet.homeMacs`; subnet and SSID are shared by
too many other networks. A manual choice from the bar (`nix-builder-gate set
on|off`) wins, and clears when a different router is seen. Losing the network,
switching between wired and Wi-Fi, or plugging in clears nothing. A refusal
looks to Nix like a failed connection, so it moves to the next builder.

**The relay behind the gate.** Two Nix daemons that pass a path on can wait for
each other for ever (Nix 2.34.8): the receiver logs one line for each file whose
content already has the file system's maximum of hard links, and the sender does
not read while it writes. `copying path ... to 'ssh-ng://...'` then stands still.
On Aka 100 files `export {};` passed and 300 blocked (2026-12-26), so a large
JavaScript closure is enough. `nix-daemon-relay.py` keeps those lines when both
sides wait. A copy that does not go through the gate (`nix copy --to
ssh-ng://simon@<host>`) still has the defect; copy as root there.

## Costs

- oomd kills whole cgroups: all running builds with nix-daemon, or a whole
  SSH session that runs a heavy evaluation.
- A build that needs more than a builder's MemoryMax fails instead of
  finishing slowly.
- Zao runs `unified`, which keeps a copy of this registry in
  `features/nix-builders/hosts.nix`. A change here must be copied there.
- Myoko's gate trusts the router MAC: a new router stops Myoko building until
  `fleet.homeMacs` is updated.
