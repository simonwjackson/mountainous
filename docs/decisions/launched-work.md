# Launched work: memory and CPU of builds

Decided 2026-12-26. Code: `modules/fleet/launch/`. Test:
`modules/fleet/launch/_tests/launch-vm.nix` (`checks.x86_64-linux.launch-vm`).

Launched work is what `forgerie-launch` starts as a build (in simon's
`launch.slice`) and what `nix-daemon` builds (in the system's `builds.slice`).
The launcher installs itself: `packaging/launch` in simonwjackson/forgerie-rs.
This repository gives only what needs root.

## Memory

**The cap is measured.** `launch-cap` sets it every 2 seconds, for both
slices, to what the slice holds plus what is free. A fixed cap on aka would
have to leave room for its games, whose peaks were 7 to 15 GB in December, and
that room would stand empty all day.

**Something else that grows does not end a run by the cap.** When less than a
twentieth is free, a slice may still grow by a twentieth, once. In that time
the launcher stops its newest filler. The kernel is the last step: it ends one
whole run, by `OOMScoreAdjust` (fillers and Nix builds 1000, the main run 100).
The gap has to be that wide: with 900 and 500 the kernel ended a large main
run before a small filler.

**No swap for launched work.** A full slice with swap crawls; zram also takes
its space from the same memory, outside the cap.

**systemd-oomd** ends one run in `launch.slice` when the slice stalls for 10 s
(50 %), before the 80 % for 30 s at which it looks at all user slices. It does
not look at `builds.slice`: it would end `nix-daemon.service` as one, with all
Nix builds of the machine, where the kernel at the cap ends one.

## CPU

Nothing is reserved. `launch.slice` is idle beside simon's other programs;
`builds.slice` is idle beside everything, and the daemon in it still answers nix
commands at once. On servers `user.slice` has weight
10 against 100 for services and games; on Myoko the desktop's session scope has
1000 against 100. `nix.daemonCPUSchedPolicy = "idle"` alone does not do this: it
orders tasks inside one cgroup, not the cgroups.

## Costs

- Nix builds that stall without reaching the cap go on stalling, at idle CPU
  weight. Nothing ends them.
- When a Nix build runs through the switch, `nix-daemon` stays in
  `system.slice` until it restarts with no build running. Until then its own
  `MemoryMax` of 85 % counts, and it is not idle beside other work.
- IO has no weights: no scheduler or `io.cost` that honours them is on.
- `fleet.builders.<name>.memoryHigh` and `memoryMax` have no effect on a
  machine with `mountainous.launch.builds`.
