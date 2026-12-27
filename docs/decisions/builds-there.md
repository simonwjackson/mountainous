# Agents' Nix builds run in a builder's own store

Decided 2026-12-26. Code: `modules/fleet/builds-there/`,
`modules/fleet/builds/build-results.nix`. Test: `checks.x86_64-linux.builds-there-vm`.

## Problem

Fuji builds nothing, but Nix makes every input of a remote build valid in the
store of the machine that asks, before it gives the build to a builder. A
trivial x86 build brought 197 paths and 477 MB to Fuji. On 2026-12-26, 40 GB
(unpacked) came in two hours, most of it the inputs of two systems for other
machines: compilers, browsers, emulators.

## Decision

The agents' `nix` on Fuji is a front (`nix-front.sh`). `nix build` goes to
`nix-build-there.py`; every other command goes to Nix as it is.

1. The plan is worked out here. Its `.drv` files go to one builder.
2. **Which builder:** one with room now (less than half of its processor used,
   nobody in its launcher's line) before one that is busy; then the one that has
   most of the direct inputs; then the faster one. The launcher says what is free.
   A native builder always comes before one that only emulates the system. A
   builder that is often away (`roams`) is offered here and not to Nix itself,
   which would wait for it in every build.
   A builder that does not take builds, or lacks a system or feature, is left out.
3. The build runs there over ssh, with no other builders. Never more jobs at once
   than `maxJobs` of that builder, over all agents; ARM builds, which aka
   emulates, have their own two slots there, as in Nix. When every builder is full, it
   waits. When the command ends here, the build ends there. What another builder
   has built already, it fetches from that one's signed store.
4. A result that the command asks for comes from the builder's signed store
   (`resultsKey`, port 5097, tailnet only), without what built it.

A builder that is off, or goes away: the next one. No builder, or an option that
the front does not know: the plain `nix build`.

**Not in the launcher's line.** Tried on 2026-12-26: a build of one second waited
four minutes, since a run nobody has seen starts beside others only with half of
the memory free. Nix builds run behind everything else on a builder and under a
memory cap, so they need no place in that line. The Queue page does not show them.

**The builders' stores are no substituters of every command.** They are only
trusted, and the front names the one that just built. A builder that sleeps would
otherwise cost every `nix` command a wait.

## Asama and Daisen

Both are declared as builders for ARM (`roams`, rule `condition`), and neither
builds: the front takes a machine only when its launcher has the role `build`,
and the condition says no while nobody states a limit for the battery's heat.
Both come after a long, watched build on the dock with a battery below 45
degrees, and Simon's word: on 2026-12-14 he ended builds on the phone.

They then build with a dark screen or on a dock, at home, on a charger. Nix
itself never sees them, so no command waits for a device in a pocket. Their
own `max-jobs` stays 0: a `nix build` typed on them goes elsewhere.

**A door of its own** (`modules/fleet/builds/_roaming/`). The agents' key lets
them in as `agents-build`, a user without rights, and opens two things: Nix's
protocol behind the gate, and the launcher's status. The gate and the launcher
are asked as Simon, through sudo, by exactly these two commands. His own account
never gets the key: Nix trusts it.

**A Nix daemon of its own**, `nix-agents.service`, on its own socket. With Nix's
`use-cgroups` (experimental) each build is a group in it. That is what makes the
heat pause possible. Tried in the VM with Nix 2.34.8:

| Frozen | What else stands still |
|---|---|
| the group of `nix-daemon.service` | every `nix` command of the machine, Simon's too |
| only `nix-build-uid-N` of the agents' daemon | nothing: his commands took 0.1 to 0.4 s |

**While the battery is too hot** the builds stand still, until the common rule
says "go on" (`guard.py`): 0.7 s after the heat was there, and 299 s long. No
answer freezes too, and after 5 minutes ends the builds. The daemon does not run
without the guard. Before each part the gate is asked again (`pre-build-hook`),
so an unplugged device ends its part, and another machine builds the rest.

**A build that is cut off never counts.** A build's shell is the first process in
its sandbox and does not hear SIGTERM. Its tool dies of it, and `if tool; then yes;
else NO` goes on and makes the wrong thing with exit code 0. So the agents' daemon
goes first, by the kernel and all at once, and its builds after it: nobody is left
who could take a result.

**Only what the device has signed counts.** When memory runs out, the kernel ends
one process of a build, and Nix has the wrong result as valid before any hook
runs. So a hook signs each result, and only while the kernel has ended none in
this daemon's group (`judge.sh`). After the first one the daemon signs nothing any
more and ends. What it left unsigned is deleted, after it, before the next one and
at boot (`sweep.sh`). Who sent the build takes only what is signed, over ssh; the
device serves no store. So it does not matter who leaves or dies when.

Known: a SIGTERM by hand to the whole unit (`systemctl kill`) reaches the tools of
a build while its shell and the daemon live, and the kernel counts none of that.
Nothing here sends one. `systemctl stop` and `restart` do it in the right order.

**A failure on such a device is no verdict.** Its memory or disk may be the
reason, so one fixed builder tries once, and its exit code counts. Only what is
the same everywhere is final at once: a wrong hash, a forbidden reference, a log
that is too long.

**Never more builds than `maxJobs`, over all connections.** Nix's `max-jobs` holds
for one connection, and a client may ask for more. So the agents' daemon has
build users of its own, as many as it may have jobs.

Tests: `checks.nix-builder-gate`, and with a launcher from forgerie-rs
(`packaging/launch/static.sh`)
`legacyPackages.x86_64-linux.tablet-builder-vm`.

**Accepted:** while the gate says yes, the agents' key can also ask the store for
other things that Nix allows a user without rights: clean out what nobody holds,
and add paths that are named by their contents. Nix has no setting against it, and
a filter would have to read its protocol. It can lose nothing that cannot be
fetched or built again.

Costs: a real failure is built twice. A build that stands still can lose its connections, and a `timeout` in it
counts the pause. What Simon builds on the device himself is not held. A `nix
build` typed there for something that an agent's frozen build makes waits for it.

## Costs

- A build takes about 2 s longer to start (4.2 s against 1.9 s for a trivial one).
- Fuji counts jobs for its own agents only. Others who build on the same builder
  are not seen, as before.
- Fuji trusts the builders' signatures. It took their results unsigned before.
- `nix-build`, `nix run` and `nix shell` still build the old way.
- When another builder's store stops answering, a builder builds the part itself
  (`fallback`), after about 30 s (`connect-timeout`). That covers cache.nixos.org too: with that one
  down, a builder may compile a large package for hours.
- Evaluation still brings sources to Fuji.
- Options that the front does not know go to the plain command, and then the
  inputs come to Fuji as before: `--rebuild`, `--keep-failed`, `--show-trace`,
  `--option`, `--store`, `--max-jobs`, `--dry-run`.

## Resting: a builder that roams

Simon, 2026-12-27: "Yes, but later." Nothing of it is switched on. A review of eee7b5d7 found, in a virtual machine:

- **A wrong part can still be used (must be fixed).** Its result is not signed, but Nix has it as valid. When the owner's own
  `nix` waits for the same part, it holds it, and the next build of the agents uses it and gets a signature.
- **A pause for heat can make a wrong result (must be fixed).** Clocks go on while a build stands still: after a pause of 40 s
  a `timeout 30` inside a build had run out, its shell wrote "NO", and that was signed.
- A full disk does the same as a full memory: the tool fails, its shell writes the wrong answer, and it is signed.
- Whoever has the key can add a signature of his own to any path there. The front asks for some signature, not for the
  device's own, and the sweep leaves such a path alone.

What held: kills for memory around the end of a tool (16 tries), power lost after a signed result, and a sweep with 120,000 links.
