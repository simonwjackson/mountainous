# `fleet switch`: a change of a machine that undoes itself

Step 2 of the `fleet` role. For every NixOS machine but fuji (it has `forgerie-update`: fuji-switch.md) and zao. It signs in as root over the tailnet, as today's switches do; whose key that may be is a later step.

```sh
python3 modules/fleet/switch/fleet.py switch yakushi COMMIT --prepare   # builds, brings, compares; changes nothing
python3 modules/fleet/switch/fleet.py switch yakushi COMMIT             # the switch
python3 modules/fleet/switch/fleet.py status yakushi                    # the last one, and what the next start takes
python3 modules/fleet/switch/fleet.py back yakushi                      # back now, while it is not confirmed
python3 modules/fleet/switch/fleet.py switch yakushi --system /nix/store/…-nixos-system-yakushi-…   # to one that is there already
```

These run from a checkout and build nothing on the caller. Give `--repo`, or set `MOUNTAINOUS`, when the commit is in another checkout. Exit code: 0 good, 1 it went back, 2 nothing was changed, 3 a person has to look.

**rakku, yari and fuji are the three votes of the vault: never switch two of them at once.** On rakku and yari the command asks
the two others just before it changes something, and refuses when the same one does not answer three times in a row. `--prepare`
says so too. The way back never asks. For a repair that cannot wait, also back to an older system: `--votes-away "why"`. The vault
then has no majority until etcd is back on this machine; the reason goes into the record and the log.

The claim `vault-votes` in Forgerie stays needed, before each switch of one of them, `forgerie-update` too. The command does not see
a neighbour whose switch is not confirmed yet, or one that begins in the same second, and `forgerie-update` on fuji does not ask.
Give the claim back when the switch has ended.

## How it goes

1. The system is built on aka from the commit, through the builders' line. The machine fetches it from the builder's signed store, holds it against the garbage collector and compares it with the one that runs. What runs now and is not to run in the new system is named there: after the switch nobody would miss it. So are the units of accounts that would restart or go, which the dry run leaves out.
   It refuses, with the numbers, when `/`, `/nix` or `/boot` has too little room: 1 GiB for `/`, what the system takes and 256 MiB more for `/nix`, other boot files and 50 MiB for `/boot`.
2. The machine writes down what it has: `/nix/var/fleet-switch/record`, and a line in `log` beside it.
3. The machine arms a timer of its own, 10 minutes, and a watchdog.
4. Only then does it run the new system, **without entering it**: neither the boot loader nor the system profile knows it (`switch-to-configuration test`).
5. The caller looks from outside, by the machine's address in the tailnet, every time with a new ssh connection. Well is: the right system runs, no unit failed that had not failed before, nothing that ran before has just stopped (what a target starts, and had run for 2 minutes; unless the new system does not start it by itself, or its dry run stops it). Any other service that ran and is there to stay (systemd starts it again when it ends, or it is called over D-Bus) is started once when it does not come back, and named; when it cannot start, that counts, the units and answers of `mountainous.switch` are there, and no service starts again and again (one that did so before the switch is named, and does not count); all that for 60 s without a break.
6. The caller confirms. The machine enters the system for its next start, reads that back, and takes the timer away.

Not well for 90 s (`mountainous.switch.patience`, for a machine with slow services), or no confirmation in 10 minutes: the machine goes back. It needs no caller and no network for that.

| What happens | What brings the system before back |
| --- | --- |
| The caller dies, the network breaks, ssh breaks | the timer on the machine |
| The switch hangs | it is ended at two thirds of the time |
| The machine restarts, loses power, panics (restarts after 10 s) | the start itself: the boot loader knows only the system before |
| systemd hangs | the watchdog, after 2 minutes; then the start itself |
| Going back is not enough: a unit does not come up, or no neighbour in the tailnet answers that answered before | the machine restarts itself, unless `mountainous.switch.mayRestart` is false in its host file, or `--never-restart` is given |
| The kernel itself hangs | a hardware watchdog. **Without one, somebody has to press the button**; then the start itself. The command says so when it begins |
| Somebody installs a third system meanwhile | nothing: it is left alone, and reported |
| Somebody chooses another system for the next start meanwhile (`nixos-rebuild boot`) | the timer takes the running system back; their choice stays, and is reported |
| The same, and the system before is not well either | reached over the tailnet: an alarm, no restart. Not reached for 2 minutes: one restart into the system they chose, and an alarm |

What a machine is there for stands in its configuration: `mountainous.switch.answers` (`tcp:631`, `http:8080/health`, or `https://name…/path` for a service with a name of its own) and `mountainous.switch.units`. The module of a service adds its own. What is silent already is named before the switch. A machine that names nothing is only asked for ssh, the tailnet and failed units.

Two things to know:

- **A slow service:** one that has stopped is waited for about 60 s and then for the patience. One that needs longer to start needs a higher `mountainous.switch.patience` on its machine, or a good switch goes back.
- **To stop something for good, do it before a switch, not during its trial.** The switch starts again what ran when it began, also on its way back.

## What it cannot undo

- **What a new version did to its data.** The way back changes programs and settings only. A service that rewrites its database at the first start needs a copy before the switch; this command makes none.
- **A disk layout, a boot loader, firmware.** It refuses a system with another kernel, initrd, kernel parameters, or table of disks: only a start can try those, and this command does not try starts. `--untried-start` takes such a system all the same. Then the first start is not covered.
- **The first start of any system.** It has run, but it has not started the machine. If it does not come up, choose the one before in the boot menu.
- **What happened meanwhile:** mail that was sent, builds that a restart cut, files that a service wrote.

When the system before cannot be entered for the next start again (a `/boot` that turned read-only), it says so as an alarm. Then do not restart the machine before somebody has looked. The machine does so itself in one case only: nobody can reach it any more, and it is sure what the next start brings.

Each `left` and each such alarm says whether what runs was checked.

It deletes nothing: no system, no generation, no snapshot, no data. A system that was not confirmed is in no list of generations; it is held in the store until the next switch, and may go with the garbage after that.

## Why not something ready made

`deploy-rs` (which app profiles use) goes back when the caller does not confirm, but from a process that ends with a restart, after it has already entered the new system for the next start; and on its way back it deletes the generation. `nixos-rebuild` has no way back by itself, so only its parts are used here: `switch-to-configuration`, and `systemd-run` for the timer.

## Its test

`forgerie-launch place --kind job -- nix build --no-link .#checks.x86_64-linux.fleet-switch-vm`, one to two hours: two machines in a tailnet of their own, a real boot loader, and every row of the table above.
