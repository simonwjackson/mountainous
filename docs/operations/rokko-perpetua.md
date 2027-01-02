# rokko: install a system, and the way back

rokko (Galaxy Tab S6, SM-T860; `tabs6` until 2026-12-31) runs Perpetua 7.4.0.
LAST KNOWN GOOD on its boot partition is Korri 7.3.4 and stays so: never run
`tabs6-esp mark-good`.

## What runs

Since 2027-01-01, 12:16 PM:
`/nix/store/isz86ks2n5q5mifxiwdnwzy7z3acys4s-nixos-system-rokko-26.11.20260923.4975466`,
with Denial 0.7.15 and Korri's bundle `38wkyci2…`. aka holds it with the root
`/home/simon/rokko-system-1b58a9d1`. Seen on the tablet:

| What | Result |
| --- | --- |
| Boot | accepted 42 s after power-on; the video decoder was ready |
| Korri | `korri-bundle-follow check`: SAME |
| Microphones | Volume 31, Digital Volume 128 |
| Touch | pinch and taps work |
| Thermistors at the start | battery 25.5 C, charger 36.0 C |
| Faked 42 C | charge pin off, -16 mA; also with the full voltage held at 4240 mV for about 4 s |
| Charge program stopped with SIGSTOP | killed after 58 s; 475/450 mA and 4150 mV; 2000/2000 mA and 4240 mV again after about 26 s |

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

An install does not change which korrid runs (docs/operations/korri-bundle.md).
So after `Accepted`:

```sh
ssh -F /dev/null root@rokko korri-bundle-follow check
ssh -F /dev/null root@rokko korri-bundle-follow switch   # only when it says DIFFERENT
```

The choice outlives the system. LAST KNOWN GOOD does not have the command: after
a return to it, send the script from a checkout, with `switch`.

```sh
ssh -F /dev/null root@rokko bash -s -- switch < modules/devices/korri/_lib/korri-bundle-follow.sh
```

## Charging

`tabs6-charge` charges by the temperature of the battery, with Samsung's steps
(`_lib/tabs6/charger/sm5705-charger-policy.h`) and at most 2 A, or 3 A from a USB-C
source that offers them at 5 V (below). Between 41 C and
39 C it pauses; below 4.00 V it goes on at 1.8 A up to 4.15 V. At 50 C and 0 C
nothing charges. Without a reading of the battery, the
charger chip or the gauge it stays at 475 mA and 4.15 V. The battery fills to
4.35 V, Samsung's value below 300 cycles. That takes three good readings first;
until then, and when the unit stops, it is 4.15 V.

Samsung's own count was 24 cycles on 2026-09-25 (sec_efs, eighth number of
`cisd_data`, `CISD_DATA_CYCLE`). The unit adds 98 for the time until 2027-01-01,
one a day, and counts from there what goes into the battery, in mAh, in
`/var/lib/tabs6-charge/charged-mah`. One cycle is 7040. From 300, 400, 700 and 1000
cycles it fills to 4.33, 4.31, 4.29 and 4.24 V. A file it cannot read means 4.24 V. No
file means that the count starts at 122, but only the first time: once there was a
count, `/var/lib/tabs6-charge-counted` exists, and a count that is gone means 4.24 V.
Write the last known number into the file to go on from there. Charging under another system is not
counted. Samsung counts cycles only, not years, and this battery is from about
2020 (inferred: `batt_after_manufactured` was 342, which fits weeks).

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-charge -o short'
```

The first line must show a temperature for battery and charger that fits the
room. `no reading` means that the device tree has no thermistors.

Each register as the chip has it, in mA and mV:

```sh
ssh -F /dev/null root@rokko bash -s <<'END'
set -eu
for a in /sys/bus/i2c/devices/i2c-*; do case $(readlink -e "$a/of_node") in */i2c@890000) bus=${a##*-} ;; esac; done
r() { echo $(( $(i2cget -y "$bus" 0x49 "$1" b) )); }
echo "charge mode: $(( $(r 0x0c) & 7 )) (5 charges)"
echo "input $(( ($(r 0x0d) & 127) * 25 + 100 )) mA, battery $(( ($(r 0x10) & 63) * 50 + 100 )) mA, at most $(( (($(r 0x12) & 63) - 2) * 10 + 4010 )) mV"
g=/sys/class/power_supply/sm5705-fuelgauge
echo "now: $(( $(cat $g/voltage_now) / 1000 )) mV, $(( $(cat $g/current_now) / 1000 )) mA into the battery"
END
```

What to expect, with the cable in and the battery in the normal range (475 mA
reads back as 450 mA for the battery: the chip has steps of 50):

| When | Input | Battery | Full voltage |
| --- | --- | --- | --- |
| Before the unit starts | as the last system left it | the same | 4.35 V on 2027-01-01 |
| First reading | 2000 mA | 2000 mA | 4.15 V |
| About 20 s later, third good reading | 2000 mA | 2000 mA | 4.35 V, never more |
| Then, only from a 3 A source: 200 mA more every 10 s | up to 3000 mA | up to 3000 mA | 4.35 V |
| Charger chip at 80 C, until 77 C | 1000 mA | 1500 mA | 4.35 V |
| No reading of the charger chip, or one at the end of its range | 475 mA | 450 mA | 4.15 V |
| Battery at 41 C and charger at 59.5 C, until the battery is at 38 C | 730 mA | as its temperature allows | 4.15 V, 4.35 V below 39 C |
| Unit stopped or killed, until its next reading | 475 mA | 450 mA | 4.15 V |
| Unit hangs: systemd kills it 60 s after its last whole round | 475 mA | 450 mA | 4.15 V, until it runs again |
| Battery at 41 C or more, above 4.00 V | 2000 mA | 200 mA, and the charge pin off | 4.15 V |

### 3 A at 5 V

The log says what the source is: `source: 3 A by pull-up`, `source: 3 A by Power
Delivery`, or why it is not one. With Power Delivery the source's own list counts,
as in stock: the pull-up then no longer says how much it can give. A computer port,
1.5 A, a USB-A cable, 9 V or anything not readable stays at 2 A. Above 2 A the
program looks at the cable, the offer and the input voltage every second. A change
takes it back to 2 A. If the input sags to 4.5 V, it goes down by 100 mA a second until
that ends, and stays there until the next cable.

### The first charge with 3 A and 4.35 V

It tests both, so stay near the tablet until it is full. Start below 60 %, screen
off. The tablet must lie on something that does not burn, with air around it.

```sh
ssh -F /dev/null root@rokko bash -s <<'END'
t() { cat /sys/bus/iio/devices/iio:device*/in_temp*"$1"_therm_input; }
g=/sys/class/power_supply/sm5705-fuelgauge
journalctl -u tabs6-charge -b -o cat -n 20
while sleep 10; do
  echo "$(date +%T) battery $(t battery) charger $(t charger) mC, $(cat $g/capacity) %, $(( $(cat $g/voltage_now) / 1000 )) mV, $(( $(cat $g/current_now) / 1000 )) mA"
  journalctl -u tabs6-charge -o cat --since '-10s' -q
done
END
```

The sensors read up to 2 C off here; the unit's own lines have Samsung's table.

| Watch | Expected | Act when | Then |
| --- | --- | --- | --- |
| First log line | `battery: 122 cycles, full at 4350 mV` | another number | 4.24 V |
| Source line | `3 A by pull-up` or `3 A by Power Delivery` | it says no and the input still goes above 2000 mA | 2 A |
| Input | 2000 to 3000 mA in six lines, about 70 s | a line with less: source or cable sags. Below 2000 mA they are too weak | another cable |
| Battery temperature | slowly up, below 40 C | 40 C, or 3 C more in 5 min | 2 A |
| Charger temperature | below 70 C | 75 C (the unit itself acts at 80) | 2 A |
| Battery current | 2.0 to 3.0 A up to about 4.2 V, then less and less | above 3.1 A | 2 A |
| Battery voltage | at most 4.35 V | 4.37 V | pull the cable |
| Above 4.24 V, which is new | current falls, temperature does not rise | the temperature still rises 10 min after 4.30 V | 4.24 V |
| Full | `full` at 4.31 V or more and 350 mA or less, far above the 81 % of 4.24 V | not full 6 h after the start | pull the cable |
| An hour after full | voltage above 4.28 V, no new charge | it charges again within 30 min, more than once | 4.24 V |
| By hand after 5, 15, 30 min and at full | cable, plug, adapter warm; back of the tablet flat | too hot to hold, a smell, a bulge, a lifted screen | pull the cable, do not charge again |

Back to 2 A within a second, until the next restart or until the file is gone:

```sh
ssh -F /dev/null root@rokko 'touch /run/tabs6-charge-2a; sleep 3; journalctl -u tabs6-charge -o cat -n 3'
```

Back to 4.24 V, for good (this ends the count, so note the old number):

```sh
ssh -F /dev/null root@rokko 'cat /var/lib/tabs6-charge/charged-mah; echo unknown > /var/lib/tabs6-charge/charged-mah; systemctl restart tabs6-charge; sleep 25; journalctl -u tabs6-charge -o cat -n 4'
```

When something is hot or smells, pull the cable first.

To undo one of the two for good: for 4.35 V, revert its commit ("the battery fills to
4.35 V"). For 3 A, add this line to `charger/stopgap.nix`; it is the file from above,
made at each start. A revert of the 3 A commit alone conflicts with the one after it.

```nix
systemd.tmpfiles.rules = [ "f /run/tabs6-charge-2a" ];
```

### See it stop

To see the stop without a warm battery, give the program another `/sys`. Only its
three readings come from there; the chip and the charge pin stay the real ones.

```sh
ssh -F /dev/null root@rokko bash -s <<'END'
set -eu
f=/run/tabs6-fake
mkdir -p $f/bus/iio/devices/iio:device0 $f/class/power_supply/sm5705-fuelgauge /run/systemd/system/tabs6-charge.service.d
echo 26165 > $f/bus/iio/devices/iio:device0/in_temp_battery_therm_input    # 25.0 C
echo 26500 > $f/bus/iio/devices/iio:device0/in_temp_charger_therm_input    # 25.0 C
echo 4100000 > $f/class/power_supply/sm5705-fuelgauge/voltage_now          # 4.10 V
ln -sfn /sys/class/power_supply/sm5705-fuelgauge/current_now $f/class/power_supply/sm5705-fuelgauge/current_now
printf '[Service]\nEnvironment=TABS6_SYSFS=%s\n' $f > /run/systemd/system/tabs6-charge.service.d/90-fake.conf
systemctl daemon-reload
systemctl restart tabs6-charge
sleep 25
echo 42700 > $f/bus/iio/devices/iio:device0/in_temp_battery_therm_input    # 42.0 C
for _ in 1 2 3 4; do sleep 10; cat /sys/class/power_supply/sm5705-fuelgauge/current_now; done
journalctl -u tabs6-charge -o cat -n 5
END
```

The log must say `stopped, battery warm`, and the current must fall to about 0 or
below. The full voltage falls back to 4.15 V. Undo it, also when something went wrong; a restart of the tablet undoes it
too:

```sh
ssh -F /dev/null root@rokko 'rm -r /run/systemd/system/tabs6-charge.service.d/90-fake.conf /run/tabs6-fake; systemctl daemon-reload; systemctl restart tabs6-charge; sleep 27; systemctl show tabs6-charge -p Environment; journalctl -u tabs6-charge -o cat -n 3'
```

After the undo the log must end with `charging` at 4350 mV.

The charger chip keeps its limits through a cable change and maybe a restart. A
system without this unit, as Korri 7.3.4, may then fill the battery only to
4.15 V. On 2027-01-01 the chip had 4.35 V (register 0x12 was 0x64).

## Who charges: the program or the kernel driver

`tabs6.kernelCharger` (`modules/devices/tabs6/_lib/tabs6/charger/`) is off:
`tabs6-charged` charges, and modprobe cannot load `sm5705_charger`. With
`tabs6.kernelCharger = true;` the driver takes its place under the same unit
name. That needs a new system and a restart, and no kernel build. Never load the
driver by hand with `insmod` while the program runs: both would write the chip.
The driver has not run on a tablet yet.

## One start that is different: rokko-try

`rokko-try once` changes the next start only; the start after it is the normal
entry again, also after a hang. It refuses while the system is not accepted.
`tabs6-boot-good` accepts nothing in such a start.

The boot votes: without them the chip may save power, and a part without a vote
of its own may hang the tablet.

```sh
ssh -F /dev/null root@rokko 'rokko-try once qnoc_sm8150.drop_boot_votes=1 && systemctl reboot'
ssh -F /dev/null root@rokko 'grep -o "rokko.try=1.*" /proc/cmdline; journalctl -k -b | grep -i sync_state'
```

"sync_state() pending due to" a NoC's user means that the votes still stand.
After a hang, hold power and volume-down until the tablet restarts, then let go:
the normal entry starts. Keep volume-down held only to choose by hand.

`rokko-try menu --dtb FILE` adds an entry to the boot menu with the same kernel
and another device tree, for a new kernel whose device tree does not start. Run
it after the install and before the restart. `rokko-try undo` takes all away.

## When a start dies before its log

`tabs6-reset-reason` logs why the PMIC last turned off, and which logs of an
earlier start survived in RAM (`/var/lib/systemd/pstore`). That log holds
errors only (`_lib/tabs6/early-log.nix`).

```sh
ssh -F /dev/null root@rokko 'journalctl -b -u tabs6-reset-reason -o cat'
```

No log survived in RAM so far. `tabs6-start-trace` therefore writes each start to
flash while it runs, and restarts one that hangs for 120 s, twice at most:

```sh
ssh -F /dev/null root@rokko 'tabs6-start-trace list; tabs6-start-trace show; cat /var/lib/tabs6-start-trace/starts.tsv'
```

How to read it, and the plan for ten cold starts: `rokko-cold-starts.md`.

## The name on the tailnet

The node is `rokko` since 2027-01-01, with its old key and address,
100.123.225.66. In LAST KNOWN GOOD, whose host name is `tabs6`, `tailscale-join`
finds another name, leaves the node alone and tries again every 30 s; that is
harmless. Never log out. To ask for a name by hand:
`tailscale set --hostname=rokko`.

## Back to the system before Denial 0.7.15

`/nix/store/gwgzc1g9dgbcs4qzw38a21bqf8wfdlzg-nixos-system-rokko-26.11.20260923.4975466`
(mountainous 33c986d2) has the same kernel, Korri bundle, microphones and decoder
unit, and Denial 0.7.12. It also has Korri's old charge loop: 2 A, without a look
at the temperature, and perhaps only up to 4.15 V. aka holds it with the root
`/home/simon/rokko-system-33c986d2`. Do not build it again: upstream's server no
longer has the packages of 0.7.12.

On aka, when the tablet does not have it any more:

```sh
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@rokko /nix/store/gwgzc1g9dgbcs4qzw38a21bqf8wfdlzg-nixos-system-rokko-26.11.20260923.4975466
```

Then:

```sh
back=/nix/store/gwgzc1g9dgbcs4qzw38a21bqf8wfdlzg-nixos-system-rokko-26.11.20260923.4975466
ssh -F /dev/null root@rokko "nix-env -p /nix/var/nix/profiles/system --set $back && $back/bin/switch-to-configuration boot && tabs6-esp status && sync && systemctl reboot"
```

It gets three counted starts too. After `Accepted`, put Denial's settings back
with the block in "Before the first start of a newer Denial": its folder is the
newest `/var/lib/denial-before-DATE` from before 12:16 PM on 2027-01-01.

## Back to Korri 7.3.4

`tabs6-esp rollback` and a restart, or volume-down at power-on and LAST KNOWN
GOOD.
