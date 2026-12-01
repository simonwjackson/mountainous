# asama heat policy: handoff (2026-12-01)

Read `docs/decisions/asama-heat.md` first. It holds every owner decision,
the measurements behind them, and the spec for the next kernel build
("Building the policy"). This file is the state of the work and what is left.

## Goal
asama (Nubia RedMagic 11 Pro, NX809J) may work hard, builds and games, without
harm to the battery or the hand. A heat policy in the kernel devicetree reacts to
the case temperature, as stock Android does, whatever program makes the heat.

## State
| Item | State |
| --- | --- |
| Case, xo, camera-flash thermistors as thermal zones (Gen4 ADC v2 series + DT) | On cairn (c1a82801, fdc29de7); running on asama (system `00a35sd5…`) |
| Case reading vs stock Android | Agrees within 0.5 °C (decision doc) |
| Heat policy (CPU/GPU caps, fan curve, backstop) | Designed and specified; **not built** |
| asama `max-jobs = 0` | On cairn (67164537); running |
| asama's host key as build client (`fleet.hostKeys.asama`) | On cairn (c5bf8a62); yari deployed; **fuji not deployed** |
| Charge-current limiting | Later phase (decision 8) |

## Next steps
1. **Build the policy kernel** from "Building the policy" in the decision
   doc. The owner has another model doing the next kernel builds, possibly
   with other patches of his own; coordinate with it, do not build a second
   kernel in parallel.
2. **Boot it** on asama (`switch-to-configuration boot` + reboot, USB cable
   in). Ask Simon before every reboot: it takes the screen and restarts Denial.
3. **Heat test on the dock**: a sustained load (e.g. a kernel build, run with
   a one-off override and watched) must hold the case at about 48 °C or below,
   the battery below 45 °C, and the fan must change speed no more than every
   few minutes. Record the result in the decision doc.
4. If it passes, **lift `max-jobs = 0`** in `lib/nx809j/system/configuration.nix`
   (and the matching lines in `docs/asama.md`, `lib/nx809j/system/README.md`).
   The owner decides whether builds return to the phone; ask.
5. **Deploy fuji** so asama can send it work (see Problems).
6. Later phase: charge-current limiting (decision 8).

## Problems open
- **fuji deploy does not finish.** Twice the build of fuji's system stalled on
  `/nix/store/7dkiccm3mmyh4kz0zfx4brmric6v55wd-sys_v0.36.0.drv`: zao's Nix
  logs "building … on fuji/yari" and "copying 0 paths" over and over while
  both builders sit idle. Not diagnosed; start with the builders' gate
  (`nix-builder-gate status` on fuji and yari) and `nix build -L` of that drv
  alone. Deploying from fuji itself fails: fuji cannot fetch the `pyxis`
  input from zao over SSH. yari was deployed as root on yari
  (`nixos-rebuild switch --flake github:simonwjackson/mountainous/c5bf8a62#yari`);
  `sudo` as simon needs a password there and on fuji. Until fuji is deployed,
  asama's aarch64 builds all go to yari.
- **Another session builds on the phone.** The Mega Man 8 recomp work ran
  `systemd-run --unit=mm8-edge-phone-build … nix build --option builders '' --max-jobs 1 --cores 6`
  as root, which overrides `max-jobs = 0`. Simon stopped it. It held the
  case at 45 °C and made the fan jump between levels. That work must build on
  fuji or yari; tell its session.
- **Charge limit not in force.** `charge_control_end_threshold` reads 80 but
  only as the firmware's default; Linux never sends the enable message unless
  the setting is written. The battery charges to 100 %. Part of the later
  charging phase; the investigation is summarised in decision 8 and was
  reported in full by a read-only helper (not saved).

## Working with the phone
- SSH: `ssh -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@asama`.
- Deploy: build the toplevel on zao (it offloads), `nix copy --no-check-sigs --to ssh-ng://root@asama`,
  then `nix-env -p /nix/var/nix/profiles/system --set` and `switch-to-configuration`
  (`boot` + reboot for kernel or DT changes). See `docs/asama.md`.
- Android for comparisons: reboot, Simon picks Android in Canoe's menu; USB
  debugging to zao works (`adb`, serial 912529810260, authorised on zao).
  `dumpsys thermalservice` gives Android's own skin value.
- The phone has no nix channels: helper scripts use
  `#!/usr/bin/env -S nix shell nixpkgs#bash nixpkgs#coreutils --command bash`.
- Fan by hand for tests: disable the zones bound to `pwm-fan`
  (`echo disabled > thermal_zoneN/mode`; the `user_space` governor is not
  built), write `cur_state` of the `pwm-fan` cooling device, enable the zones
  again afterwards.

## Leftovers
- `/tmp/nx809j-thermal-recon/` on zao (about 14 GB): extracted stock firmware and
  DTS (`dtbo_a-26.dts`, `vendor_boot_a-07.dts`) and the saved Gen4 series
  diffs. The policy build copies stock values from it; delete it after.
  Stock dumps are also in `~/nx809j-edl/`.
- Probe scripts in `/tmp` on asama and `/tmp/heatguard-probe/` on zao. Harmless.
