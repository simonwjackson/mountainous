# rokko: install a system, and the way back

rokko (Galaxy Tab S6, SM-T860; `tabs6` until 2026-12-31) runs Perpetua 7.4.0.
LAST KNOWN GOOD on its boot partition is Korri 7.3.4 and stays so: never run
`tabs6-esp mark-good`.

## Install

Build on aka. Keep a root there (`--out-link`), or the weekly clean-up takes the
kernel, which needs 20 to 45 minutes. Look first at what compiles: a kernel
(`linux-perpetua-gts6lwifi`) must not be in the list unless it changed, and no
Rust package with system `aarch64-linux`, which would compile under emulation
for hours (`_lib/tabs6/korri-cross.nix`).

```sh
nix build --dry-run .#nixosConfigurations.rokko.config.system.build.toplevel
top=$(nix build --out-link ~/rokko-system --print-out-paths .#nixosConfigurations.rokko.config.system.build.toplevel)
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@rokko "$top"
ssh -F /dev/null root@rokko "nix-env -p /nix/var/nix/profiles/system --set $top && $top/bin/switch-to-configuration boot && tabs6-esp status"
ssh -F /dev/null root@rokko systemctl reboot
```

`switch-to-configuration` calls `tabs6-esp install`: do not call it as well.
The status must say `tabs6-current+3-0.conf` and, for `lastgood`, the Korri
system.

## Before the first start of a newer Denial: keep its settings

LAST KNOWN GOOD runs Denial 0.7.12. Denial 0.7.15 rewrites `shortcuts.json` from
schema 14 to 15. 0.7.12 moves such a file aside and starts with the default
shortcuts (docs/asama.md, "The switch to Denial 0.7.15, and the way back").
Before the restart into the new system, copy both folders aside on the tablet.
Owner and modes stay. Each copy has a folder of its own, and none is written
over: `/var/lib/denial-before-perpetua` is the state of 2027-01-01, 7:23 AM.

```sh
ssh -F /dev/null root@rokko bash -s <<'END'
set -eu
keep=/var/lib/denial-before-$(date +%F-%H%M)
mkdir -m 700 "$keep"
readlink -e /run/booted-system > "$keep/system"
cd /home/simon
cp -a --parents .config/denial .local/state/denial "$keep/"
for dir in .config/denial .local/state/denial; do
  diff -r --no-dereference "$dir" "$keep/$dir" || echo "$dir: Denial wrote meanwhile; look at the lines above"
done
sync
ls -ld /var/lib/denial-before-*
END
```

After a return to a system with an older Denial (LAST KNOWN GOOD, or the one
named in `system`), put them back: give the folder after `-s --`. Denial must
not run while you do. What the newer Denial wrote stays beside them as
`denial.newer-DATE`. Take the older system that is on the tablet, and do not
build 0.7.12 again: upstream's server no longer has its packages.

```sh
ssh -F /dev/null root@rokko bash -s -- /var/lib/denial-before-DATE <<'END'
set -eu
keep=$1
test -d "$keep/.config/denial" && test -d "$keep/.local/state/denial"
if nix-store -qR /run/booted-system | grep -q -- '-denial-0\.7\.15$'; then echo 'This system runs 0.7.15: nothing to put back'; exit 1; fi
systemctl stop getty@tty1.service
loginctl terminate-user simon || true
for _ in $(seq 20); do pgrep -u simon -x deniald > /dev/null || break; sleep 1; done
if pgrep -u simon -x deniald; then echo 'Denial still runs'; exit 1; fi
cd /home/simon
newer=denial.newer-$(date +%F-%H%M)
for dir in .config .local/state; do
  test ! -e "$dir/$newer"
  mv "$dir/denial" "$dir/$newer"
  cp -a "$keep/$dir/denial" "$dir/denial"
done
sync
systemctl reboot
END
```

## What the next start does

systemd-boot gives the new system three starts. `tabs6-boot-good` checks the
counter and LAST KNOWN GOOD, then waits up to five minutes until sshd,
NetworkManager, korrid, flash write-through, charging, the watchdog, the
display with Denial, touch, Wi-Fi, the charge gauge and the sound card are
there, in three looks 5 s apart. Nobody has to do anything.

| Result | Log of `tabs6-boot-good` | Next start |
| --- | --- | --- |
| All there | `Accepted N s after power-on` | this system |
| Something absent for 5 minutes | `Not ready after 300 s (absent: …)`, then a restart | LAST KNOWN GOOD |
| The start dies before the unit runs | nothing | this system again, three starts in all |
| Counter or fallback not verified | `RECOVERY REQUIRED`, the unit fails, no restart | not decided: look before you restart |

Wi-Fi counts when `wlan0` exists, which needs the modem firmware. It does not
have to be connected. Sound counts when the card exists; nobody listens.

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-boot-good -o cat; tabs6-esp status; uname -r'
```

## After the start: Korri's service bundle

An install does not change which korrid runs. Korri keeps its services
(korrid, InputPlumber, inputd, the signer) in a bundle of their own, and a new
system only names one for a device that has none (Korri
`services/inputd/deploy/README.md`, "Full host maintenance gate" and above).
The tablet ran the korrid of 2026-12-17 under the system of 2027-01-01 until
somebody looked. So after `Accepted`, check, and switch when it differs:

```sh
ssh -F /dev/null root@rokko bash -s -- check <<'END'
set -eu
system=$(readlink -e /run/booted-system)
test "$(readlink -e /run/current-system)" = "$system"
bundle=$(sed -n 's/^Environment="KORRI_BUNDLE_INITIAL_PACKAGE=\(.*\)"$/\1/p' "$system/etc/systemd/system/korri-bundle-selector.service")
test -x "$bundle/bin/korrid"
if [ "$1" = switch ]; then
  if systemctl list-units --no-legend 'korri-game-*' | grep -q .; then echo 'A game runs: end it first'; exit 1; fi
  "$system/sw/bin/korri-bundle-select" switch "$bundle" "$system/sw/bin/systemctl"
fi
active=$(readlink -e /nix/var/nix/gcroots/korri-bundle/active)
running=$(readlink -e "/proc/$(systemctl show korrid -p MainPID --value)/exe")
echo "system:  $bundle"; echo "active:  $active"; echo "running: $running"
if [ "$active" = "$bundle" ] && [ "$running" = "$(readlink -e "$bundle/bin/korrid")" ]; then echo SAME; else echo 'DIFFERENT: run this again with switch'; exit 1; fi
END
```

With `switch` in place of `check`, Korri restarts its services, waits up to
30 s for them, and takes the old bundle back when they fail.

The choice outlives the system. After a return to LAST KNOWN GOOD, korrid is
still the newer one: run the block with `switch` there too. It takes the bundle
of the system that runs.

## Charging

`tabs6-charge` charges by the temperature of the battery, with Samsung's steps
(`_lib/tabs6/charger/sm5705-charger-policy.h`) and at most 2 A. Between 41 C and
39 C it pauses; below 4.00 V it goes on at 1.8 A up to 4.15 V. At 50 C and 0 C
nothing charges. Without a reading it stays at 475 mA.

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-charge -o short'
```

The first line must show a temperature for battery and charger that fits the
room. `no reading` means that the device tree has no thermistors.

## When a start dies before its log

`tabs6-reset-reason` logs why the PMIC last turned off, and which logs of an
earlier start survived in RAM (`/var/lib/systemd/pstore`). That log holds
errors only (`_lib/tabs6/early-log.nix`).

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-reset-reason -o cat'
```

## Once: from the trial of 2026-12-31

The trial left its own entry `tabs6-current.conf` with its kernel in
`/tabs6/trial`, and Korri's entry as `tabs6-current.conf.saved`. An install
replaces the first, writes its kernel to `/tabs6/current` and never reads the
other two. From then on `rokko-trial.sh restore` refuses, because
`/tabs6/current` no longer holds Korri's kernel. Korri stays in LAST KNOWN GOOD.

Before the restart out of the trial system, give it the stop order that the new
system has (Wi-Fi before the modem). Without it the last writes may not reach
flash:

```sh
ssh -F /dev/null root@rokko 'mkdir -p /run/systemd/system/rmtfs.service.d && printf "[Unit]\nBefore=NetworkManager.service wpa_supplicant.service\n" > /run/systemd/system/rmtfs.service.d/90-stop-order.conf && systemctl daemon-reload && sync && systemctl reboot'
```

After `Accepted`, remove what the trial left (42 MB on the boot partition, and
its root in the store):

```sh
ssh -F /dev/null root@rokko bash -s <<'END'
set -eu
tabs6-esp status | grep -q '^current .*(tabs6-current.conf)$'
loop=$(losetup --find --show --sector-size 512 /dev/disk/by-partlabel/cache)
dir=$(mktemp -d)
trap 'umount "$dir"; losetup -d "$loop"; rmdir "$dir"' EXIT
mount -t vfat "$loop" "$dir"
grep -q '^linux /tabs6/current/Image$' "$dir/loader/entries/tabs6-current.conf"
rm -rf "$dir/tabs6/trial" "$dir/loader/entries/tabs6-current.conf.saved"
sync -f "$dir"
rm -f /nix/var/nix/gcroots/tabs6-trial
END
```

## The name on the tailnet

The saved node still asks for the name `tabs6`, so `tailscale-join` sees a
running node with another name, leaves it alone and tries again every 30 s. Ask
for the new name once. The node, its key and 100.123.225.66 stay; never log out.

```sh
ssh -F /dev/null -o HostKeyAlias=rokko root@100.123.225.66 'tailscale set --hostname=rokko; sleep 5; tailscale status --self --peers=false; systemctl restart tailscale-join; systemctl is-active tailscaled'
```

The name `tabs6` stops to resolve at that moment. In Korri's LAST KNOWN GOOD
system, whose host name is `tabs6`, the same unit then retries; that is harmless.

## Back to Korri 7.3.4

`tabs6-esp rollback` and a restart, or volume-down at power-on and LAST KNOWN
GOOD.
