# linux-perpetua on the Galaxy Tab S9 Ultra (tabs9u, host `daisen`)

The tablet has two kernels. `mountainous.tabs9u.kernel` selects one:

| Value | Kernel | Source |
|---|---|---|
| `"port"` (default) | Linux 7.2.9 | `modules/devices/tabs9u/_lib/tabs9u/kernel.nix`, the gts9u Ubuntu port |
| `"perpetua"` | linux-perpetua 7.3.7 | `modules/devices/tabs9u/_lib/tabs9u/perpetua.nix`, the source that asama pins through `nixos-nx809j` |

The rest of `docs/tabs9u.md` stays true for both.

## What is proven

Perpetua runs on the tablet. Measured in the night of 2026-12-24 with the kernel K1
(`/nix/store/h4ll1nyn…-linux-perpetua-gts9uwifi-7.3.7`):

| Part | Result |
|---|---|
| Storage | Reads 1.5 to 1.7 GB/s |
| GPU | Mesa 26.3.2 without `sysmem`: no GPU fault. A page that draws ran for 15 minutes at 59 to 60 fps, in Chromium through Vulkan |
| Audio DSP | Starts on its own bus path with `icc_bwmon` loaded. No reset. Sound works |
| Motion sensors | Accelerometer 9.94 m/s² on Z, compass, light 0 lux in the dark |
| Cameras | All four give a picture in `braun`, as webcams, in PipeWire and in Chromium |
| Fingerprint reader | `fprintd-list` shows it. No scan |
| Video | 1080p60 and 4K60 in software: AV1, VP9 and H.264. HEVC does not play |
| Endurance, two runs in 28 minutes | No GPU fault, no I2C or ext4 error, no failed unit, the DSP runs. 37 to 49 °C at the hottest place |
| Trial guard, switch hook | See `docs/tabs9u.md`, "Update and recover" |

**Not proven:**

* A start after a power-off.
* Why the touchscreen sometimes times out. Touch works by hand, but `patches/0011` is no fix.
* The pen and the keyboard cover.
* The watchdog. It did not reset the tablet.
* A sleep of hours, its drain, and the wake-up by the power button and the cover.
* The secure start of the fingerprint reader, and so a scan.

## How it boots

Samsung's ABL resets on every DTB except one (sha256 `613b3bb7…58ccc4`). So ABL
still gets that DTB. Perpetua has its own tree built in and replaces ABL's tree
before it uses it (`ARM64_FDT_HANDOFF`):

| Partition | Contents | Against the 7.2.9 set |
|---|---|---|
| boot | Perpetua's Image.gz, then the proven DTB | another kernel |
| init_boot | `modules/devices/tabs9u/_lib/tabs9u/init` with busybox | same bytes |
| vendor_boot | proven DTB, command line, bootconfig | one more word: `tabs9u.handoff` |
| dtbo | not a DT table | same bytes |

From ABL's tree the kernel takes the memory map, the reservations and the
ramdisk. The ramdisk also carries bootconfig, which the kernel rejects on the tablet
(`docs/tabs9u.md`). The command line comes from the built-in tree.
ABL's `console=null` does not reach the kernel. A word of vendor_boot is kept
only when `keep-bootargs` in the DTS names it.

* Without `tabs9u.handoff` in vendor_boot the same kernel runs on ABL's tree.
* When the handoff fails, the kernel also goes on with ABL's tree
  (`patches/0006`). Perpetua itself would stop there without a message.

The tablet runs with `tabs9u.handoff`. The other two cases were seen only in QEMU, with
the proven DTB.

`check-handoff.sh` runs the kernel's own handoff code on the build host with the
proven DTB, and `compare-dtb.py` compares the two trees. The boot images do not
build when either one fails. `differences.txt` gives a reason for each
difference. A voltage outside the port's range cannot have an exception.

## Build

On aka, as `~/gts9u/PREP.md` says:

```
nix build .#tabs9u-perpetua-kernel     # the kernel, 27 to 33 minutes, hours when aka is full
nix build .#tabs9u-perpetua-system     # the whole system
nix build .#tabs9u-perpetua-sets       # finished boot sets, see below
nix build .#checks.x86_64-linux.tabs9u-perpetua-images
nix build .#tabs9u-perpetua-installer  # ZIP; needs enrolled = true
```

After a small change use the warm tree on aka instead. `warm.sh OUTPUT_DIR` in
`modules/devices/tabs9u/_lib/tabs9u/perpetua` gives a boot set and the modules in about 1 minute. A clean
build has the final word.

## Try it

**From the running tablet** (the 7.2.9 system). Copy the finished system, make it
the next generation, restart:

```
nix copy --no-check-sigs --to ssh://root@TABLET SYSTEM
ssh root@TABLET 'nix-env -p /nix/var/nix/profiles/system --set SYSTEM && SYSTEM/bin/switch-to-configuration boot && reboot'
```

The switch hook writes the four partitions and keeps the old set in
`/var/lib/tabs9u`. The system brings the module blacklist that the audio DSP
needs, see "The audio DSP and the bus votes".

**From TWRP, with the 7.2.9 system installed.** This changes only the kernel. The
system stays the 7.2.9 one, so it runs the suspend cycle and loads the audio DSP
without waiting. That is safe only when the 7.2.9 system has `icc_bwmon` and
`videocc_sm8550` in its module blacklist. Copy `boot-sets/` and `modules/` of `tabs9u-perpetua-sets` into
the flashing kit, then:

```
~/gts9u/bin/push-boot-set.sh perpetua
```

It puts the modules into `/lib/modules` of the root and writes the four images.
`push-boot-set.sh normal` goes back.

**From TWRP, without a working system:** install the Perpetua ZIP as
`docs/tabs9u.md` describes. It erases userdata. It has both systems: Perpetua is
generation 2 and starts, 7.2.9 is generation 1.

## Test a new kernel from memory

`tests/ram-test` starts a new Perpetua kernel with `kexec` from the running one. It
writes no partition: all disks are read-only and none is mounted. It tests the
watchdog, the touchscreen, the camera drivers and QTEE, reports on the USB serial
port, gives a shell there, and restarts into the installed system after 15 minutes.
On aka:

```
modules/devices/tabs9u/_lib/tabs9u/perpetua/tests/ram-test/build.sh NEW_KERNEL RUNNING_KERNEL IMAGES OUTPUT_DIR
```

Copy OUTPUT_DIR to the tablet, start `cat` on the computer's `/dev/ttyACM*`, then:

```
systemd-run --unit ram-test bash OUTPUT_DIR/run.sh watchdog   # first, once: see "The watchdog"
systemd-run --unit ram-test bash OUTPUT_DIR/run.sh kernel
```

Not run on the tablet: without a watchdog that works, a hang needs hands. A good
result means that the kernel, its device tree and the new drivers start. A
bad one can also come from `kexec` itself: the new kernel gets the hardware as the
old one left it, not as ABL does. Start the running kernel in the same way before
you blame the new one. Not in this test: Wi-Fi, the audio DSP, NixOS.

The kernel's own handoff code accepts the tree that `kexec` passes, and the whole
way ran in QEMU. One trap showed there. The interrupt controller keeps its tables at
the addresses of the old kernel. When a new kernel lies on them it takes them for
reserved tables and overwrites itself. `run.sh` compares the addresses and stops.

## The watchdog

The tablet has a watchdog in Samsung's hypervisor (Gunyah). Samsung's own kernel
uses it (`gh_virt_wdt.ko`, SMC 0x86000005 to 0x86000008), and Perpetua has the driver
for the same calls (`gunyah_wdt`). `patches/0012` adds the UUID of this older
hypervisor. The node `qcom,kpss-wdt` stays out of the tree: that hardware belongs to
the hypervisor.

The longest time is 32 seconds, and `nowayout` is off. The driver stops the watchdog
when it loads. Nothing starts it, and `RebootWatchdogSec` is off.

**It did not reset the idle tablet** (2026-12-24, 7.3.7 with the module: opened, never
petted, 60 seconds). The driver reported no error. The public source of a later
Gunyah gives a reason, not measured here yet: when all CPUs of a VM are in a state of
the whole system, the hypervisor stops the watchdog of that VM, and at the next
wake-up it starts it again with the full time (`watchdog_freeze(wdt, true)` in
`hyp/misc/watchdog/src/watchdog.c`, `lpm_state` in `hyp/vm/psci_osi`). Linux goes to
that state (`cluster_sleep_1`, 0x4100c344) after 10 ms without work. A bark interrupt
is not necessary there: the bite does not depend on the VM.

So the watchdog can only help when at least one CPU does not sleep: a CPU in an
endless loop, or one that waits for a bus that does not answer. It does not see a
tablet where every process waits. For that case: `kernel.hung_task_panic=1`,
`kernel.softlockup_panic=1` and `panic=10`, which is on the command line. While a
program holds `/dev/cpu_dma_latency` open with the value 0, no CPU goes to a deep
state, and the watchdog should see each kind of hang. That costs power.

`tests/watchdog.sh` tests this: `look` reads, `count` shows the clock without a
restart, `bite` proves the reset. `bite` has not run. It is also not known if the tablet starts by
itself after a bite, or waits in Samsung's upload mode.

On a kernel without the patch, load `gunyah_wdt_dev.ko` and `gunyah_wdt.ko` of
`tests/modules`. There are no module signatures, so `insmod` is enough.

## Go back to 7.2.9

* The tablet runs: `nix-env -p /nix/var/nix/profiles/system --switch-generation N`,
  then `/nix/var/nix/profiles/system/bin/switch-to-configuration boot`, then
  reboot. N is 1 after the Perpetua ZIP.
* The tablet does not start: in TWRP run `restore.sh` of the saved 7.2.9 set and
  point `nix/var/nix/profiles/system` of the root to the link of that
  generation. Both must change together: a system has modules for one kernel.

## When the first boot fails

`tabs9u-perpetua-sets` has one folder per case in `boot-sets/`. `bash
FOLDER/restore.sh` in TWRP writes it. All folders start the same system with the
same modules. Read `/proc/last_kmsg` in TWRP first.

| What you see | Set | What it changes |
|---|---|---|
| Nothing, or a reset, and no Linux text in last_kmsg | `perpetua-abl-tree` | The kernel keeps ABL's tree, the one that 7.2.9 runs on |
| Linux text that ends early | `perpetua-loud` | Names each driver as it starts |
| The system stops or the root turns read-only at `tabs9u-panel` | `perpetua-no-cycle` | No suspend cycle. The panel stays dark; use SSH over USB |
| UFS errors, a root that does not mount, or files that read wrong, at another time | `perpetua-slow-ufs` | The UFS crypto engine keeps its slow clock, as in the first Perpetua kernels. When the fault stays, the clock is not the cause |

`perpetua-slow-ufs` is the only one with another `boot` partition: the same kernel
with `sm8550-samsung-gts9uwifi-slow-ufs.dts` in it. `perpetua-abl-tree` has the
slow clock too, because the port's tree does not have it either.

## The clock of the UFS crypto engine

The engine is in the path of every transfer, encrypted or not. Its clock starts
at 19.2 MHz, and then the UFS reads at most about 300 MB/s. The built-in tree
gives it 100 or 201.5 MHz, as the port's overlay does for 7.2.9, which reads 1.6 to
1.7 GB/s on this tablet. K1 reads 1.5 to 1.7 GB/s. To check it on the tablet:

```
grep ufs_phy_ice_core /sys/kernel/debug/clk/clk_summary   # 201500000 under load
dd if=/dev/disk/by-partlabel/userdata of=/dev/null bs=8M count=512 iflag=direct
```

Why it is safe, from the source of 7.3.7:

* The UFS driver takes any number of clocks: it reads `clock-names`, and rate N of
  `opp-hz` belongs to clock N. The lane clocks have their own list by name, so the
  ninth clock cannot get into it.
* The driver of the engine (`qcom,ice`, the node `crypto@1d88000`) takes the same
  clock by its own name, `core`. It only turns it on and off, and never sets a
  rate. The clock stays on while one of the two needs it.
* The clock driver and the table of rates are those of 7.2.9.

## The audio DSP and the bus votes

On 7.2.9 the start of the audio DSP reset the whole tablet (2026-12-23). The device
tree gives the DSP no bus path of its own, so it lives on the votes that the
buses have since the boot. The kernel drops these (`sync_state`) as soon as every
user of every bus has a driver. Then the way from the DSP to the memory is at 0.

The kernel counts all bus providers together, 14 here, and drops nothing before
the last one is complete. In the Perpetua tree these keep one open:

| User without a driver | Holds | In Perpetua |
|---|---|---|
| `pmu@24091000`, `pmu@240b6400` (`icc_bwmon`) | `interconnect-1`, `interconnect@24100000` | blacklisted, but daisen loads it, see below |
| `crypto@1dfa000` (`qcrypto`) | `interconnect-1`, `interconnect@1700000` | the node is off, so it holds nothing |
| `clock-controller@aaf0000` (`videocc_sm8550`) | no bus. It holds the power domains and `gcc` | blacklisted |

So with `icc_bwmon` blacklisted all 14 keep their votes, and `qcrypto` is not
necessary. `videocc_sm8550` stays blacklisted because the start of the DSP was
measured without it. `modules/devices/tabs9u/_lib/tabs9u/board.nix` has the list for both kernels.

The cost: the buses stay at full bandwidth.

**The real fix works on the tablet** (2026-12-24). The DSP has a path of its own, which
its driver holds from before the start until the DSP votes for itself. The port
took that path out because it is never complete: the port also turns off one of its
buses, `lpass_ag_noc`, after a boot that stopped near it. Samsung's own tree has
that bus on, and the driver in 7.3.7 touches no register of it, so the reason is
doubtful, but a mistake there costs the boot. So the path here ends before that
bus. It covers `LP0`, the only vote on the DSP's side.

While the blacklist is there the path changes nothing. With the path the DSP is a
user of two of the buses, so the votes of the boot also stay until its driver binds.
That driver votes before it does anything else, and takes its vote back when the DSP
votes for itself. `tests/dsp-path.sh` tests it in three steps. The DSP started in the
third one, with `icc_bwmon` loaded, and the tablet did not reset. Run them again after
a change of this path:

1. `look`, at any time, reads only. The path is complete when the DSP's device is on
   4 of 4 buses.
2. `prepare`, reboot, `start`. The DSP starts with the votes of the boot, as always, and
   the script records its own. There must be four lines with `peak_bw=4294967295`, and
   later four with `peak_bw=0 agg_peak=2147483647`. The last number is the vote of the
   boot, which is still there.
3. `prepare`, reboot, `start icc_bwmon`. This is the real test. The last four lines must
   end with `agg_peak=0`, `qns_lpass_aggnoc` is at 0, and the DSP runs. When the tablet
   resets instead, the next boot leaves the DSP off. Remove
   `/var/lib/tabs9u/adsp-started` to have sound again.

`mountainous.tabs9u.releaseBootVotes = [ "icc_bwmon" ];` takes the name off the
blacklist. daisen has it. The reset on 7.2.9 was measured with `qcrypto`, `icc_bwmon` and
`videocc_sm8550` together, so it is not certain that LP0 was the cause:
`videocc_sm8550` also holds the power domains. It is still on the blacklist and not
tested. Test it alone.

`videocc_sm8550` alone brings no video decoder. The node `video-codec` of Perpetua is
off, because the decoder starts only with firmware that Samsung signed.

## Video

Chromium decodes in software here. Measured on the tablet, 2026-12-24: 1080p60 and 4K60
play in AV1, VP9 and H.264, with at most 3 of 720 frames dropped. HEVC does not play.
Hardware decode needs all of these. None was tried on the tablet:

1. `videocc_sm8550` off the blacklist. The DSP has its own bus path now, but its start with
   this driver loaded is not tested.
2. `&iris { status = "okay"; }` in the tablet's DTS. `sm8550.dtsi` has the node
   turned off.
3. Firmware with Samsung's signature. The driver asks for `qcom/vpu/vpu30_p4.mbn`,
   and `firmware-name` in the DTS names another file. Other SM8550 devices use
   their own `vpu30_4v.mbn`. The tablet's file has not been located, and it must
   stay out of Git and the Nix store.
4. A switch for Chromium. nixpkgs builds it with V4L2 decode for aarch64, but the
   feature `AcceleratedVideoDecoder` is off by default (153.0.8010.52). Put it into
   the one `--enable-features` of `modules/desktop/browser/ungoogled-chromium.nix`, because
   Chromium keeps only the last such switch.

## The panel after a cold boot

The port's kernel finds the panel's controller dead (ID `00 00 00`) until one
suspend cycle restarts the display hardware. Perpetua switches that hardware off
and on once on every SM8550, for the same kind of fault on another device. It is
not known if that is enough here. `tabs9u-panel` looks at the ID and runs the
suspend cycle only when it is wrong. After a restart the panel answers. A start after a
power-off is not tried yet. The cycle also suspends the UFS, and a
failure there loses the root filesystem. To run the cycle by hand, for a panel
that answers but stays dark: `tabs9u-panel-cycle`.

The port's DisplayPort driver waits for the end of a first suspend. When the cycle
is not necessary, `tabs9u-panel` uses the kernel's `freezer` test for that. It
stops the processes for a moment and suspends no device. With the set
`perpetua-no-cycle` DisplayPort stays off.

## Sleep

`modules/devices/tabs9u/_lib/tabs9u/sleep.nix`, on with Perpetua (`mountainous.tabs9u.sleep.enable`). The tablet
went through deep sleep on 2026-12-24 with `perpetua/tests/sleep-test.sh`: all levels of
the kernel's own test, then 20 real ones of a minute in a row, woken by the clock. Then
eight more through `systemctl suspend` with the units below: each time the storage, the
sound, Wi-Fi and Tailscale (after 21 to 23 seconds) and the sensors came back, and the
cameras, the panel and the GPU worked after the last one. The virtual machine
(`nix build .#checks.x86_64-linux.tabs9u-sleep`) tests a good sleep, a refused one, and one
that hangs. Not tried yet on the tablet: the power button and the cover as wake-up, a sleep
of hours, and the drain.

| It sleeps | It does not sleep |
|---|---|
| `systemctl suspend`, or Sleep in Denial's power menu | After a time without use: logind has no idle action, Denial's is off (`modules/devices/tabs6/_lib/tabs6/settings-defaults.json`), and korrid is not told of a sleep state |
| When the cover closes (logind, `SW_LID`), also on the charger | With the power button. It switches the screen, as before (Denial, `powerButtonAction`) |
| | With a closed cover and a second monitor. In the first two minutes of a start |

It wakes by the power button (`pmic_pwrkey`), by opening the cover (the keyboard cover
reports through the pen's controller, GPIO 154; a plain cover through `Book Cover` of
`gpio-keys`, GPIO 107), by Volume Up and by the alarm of the clock. Denial locks and
darkens the screen before each sleep. After it the screen stays dark until the power
button or the cover. When the cover is still closed, logind goes back to sleep.

Before this, a closed cover switched the tablet **off**: Korri's product does that on a
device without a declared sleep. Without sleep the cover does nothing now.

### What happens around a sleep

1. `tabs9u-sleep` runs `sleep/before.sh`: the sensors let go of the DSP, Wi-Fi leaves its
   driver, the pen and the battery cannot wake the tablet, a mark goes to the disk, and
   `sleep_guard` loads. An error here means no sleep; everything is put back.
2. Deep sleep, never the light one.
3. `sleep/after.sh` runs from memory: a write to the root, then the mark and the guard go,
   Wi-Fi gets its driver, and `tabs9u-sensors-wake` starts the sensors again.

The time limits are 75 seconds before and 150 after. Nobody waits for the second part.

### When a sleep fails

* A way down or up that takes longer than 45 seconds restarts the tablet
  (`sleep/sleep_guard.c`). So does a root that does not come back, because nothing can be
  saved then.
* The mark `/var/lib/tabs9u/sleep-started` is still there after that. `tabs9u-sleep-off`
  then turns sleep off, Denial's menu has none, and the cover does nothing. The end of
  the kernel log is in `/var/log/tabs9u-sleep-hang.log`, when the memory kept it. To try
  again: `rm /var/lib/tabs9u/sleep-started /run/systemd/sleep.conf.d/tabs9u.conf`.
* The guard cannot help when the tablet sleeps and nothing wakes it, or when all CPUs
  stop. Then hold Power and Volume Down. Sleep is off after that too.

### The sensors

`hexagonrpcd` waits in a call to the DSP. When the kernel freezes it, that call is lost, so
it ends before the first sleep and stays away until the tablet restarts. Two reasons:

* The DSP keeps the configuration. Without the daemon the accelerometer, the gyroscope, the
  compass and the light sensor still give readings (2026-12-24).
* Each run of the daemon keeps one of the five FastRPC sessions for ever. With a new run
  after each sleep, the fifth found "No session available".

So `tabs9u-sensors-wake` waits for a reading and starts only `iio-sensor-proxy` again, and
Denial follows the new one. When that fails once, the sensors stay away until the next
restart (`/run/tabs9u-sensors-lost`), and rotation and brightness stop.

### What the port saw, with 7.2

| Fault | What it was | Here |
|---|---|---|
| Black screen, needs a forced restart | Wi-Fi hangs in the early resume (`ath12k` in `mhi_sync_power_up`), in `s2idle` too | Wi-Fi leaves its driver before each sleep, as the port does since package 2.65 |
| The root becomes read-only | The UFS PHY does not calibrate, now and then | Same PHY driver and the same two patches of the port, so it can happen here |
| The tablet wakes at once | The pen reports its charge | It cannot wake the tablet |

The UFS driver turns the PHY off at every system sleep, also in `s2idle` (`spm_lvl` is
level 5 for each SM8550). So light sleep does not avoid the second fault.

### Test

`sleep/test.sh` sleeps five times through `systemctl suspend`, without hands, and checks
the storage, Wi-Fi, Tailscale, the sensors, the panel and the sound after each, then the
cameras and the GPU. `test.sh look` says what holds the sleep off and what may wake the
tablet. `perpetua/tests/sleep-test.sh` goes through the levels of the kernel instead.
`tabs9u-panel` runs only the level `freezer`, because the panel answers with Perpetua.
`tabs9u-panel-cycle` is the level `platform`.

## The port's patches

60 files in `kernel/patches` of the port. "Carried" means `prepare.sh` takes the
port's file. "Own copy" means the same change is in `perpetua/patches`, because
Perpetua's code around it differs.

| Patch | Here | Reason |
|---|---|---|
| add-samsung-sec-log-console, keep-sec-log-previous-index-current | carried | The only log after a failed boot |
| match-samsung-sm8550-eusb2-phy-init, configure-nxp-ptn3222-from-dt | carried | USB 2.0 does not enumerate without them |
| qmp-ufs-reset-serdes-before-power-down, qmp-ufs-assert-pcs-reset-before-calibration | carried | UFS after a suspend cycle, and each cold boot has one |
| match-samsung-geni-i2c-100khz-timing | carried | Keyboard cover |
| tcpm-adopt-retained-source-ufp-role, tcpm-use-retained-sink-data-role | carried | The SM5714 driver uses both |
| msm-dp-allow-unresolved-usbc-bridge, msm-dp-associate-bridge-of-node, msm-dp-defer-oob-hpd-until-resume, drm-bridge-oob-ignore-unchanged-status | carried | DisplayPort through the SM5714 |
| set-mi2s-codec-dai-format | carried | Perpetua configures one codec of a link; this board has four |
| hi847-libcamera-compliance | carried | Rear ultra-wide camera |
| hi847-add-devicetree-power | own copy 0007 | Same change. The port's file has wrong line counts |
| support-samsung-goodix-16-byte-events, suppress-goodix-touch-while-spen-hovering | own copy 0001 | Merged with Perpetua's double tap |
| expose-separate-gpu-kms-resources | own copy 0002 | Same change |
| unpark-pcie0-pipe-mux | own copy 0003 | Same change |
| ipcc-mask-summary-during-suspend | own copy 0004 | Same change |
| fastrpc-publish-after-session-init | own copy 0008 | Same change. Without it the sensor daemon can open the DSP too early |
| add-gts9uwifi-dtb | own copy 0005 | With the Kconfig entries |
| build-wcn-pcie-providers-in | not needed | Perpetua's Kconfig offers the option; `kernel.config` sets it |
| wcn7850-pwrseq-cold-reset-aop | not needed | Perpetua resets WLAN and sends the strings itself (`qcom,aoss-pdc-config`) |
| qcom-geni-cancel-before-abort | not needed | Perpetua cancels first. It changes FIFO transfers only; the touchscreen uses GPI |
| qcom-q6v5-mask-completed-handover-irq | not needed | Perpetua turns the interrupt off after the first signal |
| msm-adreno-bound-fault-coredump-wait | not needed | Perpetua has the same limit of 1 second |
| msm-dpu-reassign-resources-with-encoder | not needed | Perpetua keeps the resources of a colour change |
| arm-topology-use-boost-frequency-reference | not needed | Perpetua uses `max_table_freq` |
| ipcc-reserve-gts9u-runtime-channels | carried | The driver of the secure processor adds its node at run time |
| qcom-early-glink-prepare, qcom-glink-early-tx-intent, qcom-pas-opt-out-auto-boot, qcom-pas-handover-grace | not needed | For the compute DSP node of the port's NPU module |
| cpufreq-recompute-software-boost-limit | left out | Matters only after CPU boost is turned off again |
| arm64-report-soc-marketing-name | left out | Text in /proc/cpuinfo |
| ignore-console-null | left out | The port does not apply it. The handoff drops `console=null` |
| fastrpc-publish-first-session, fastrpc-prepared-cdsp-module, …-7.2.8 | left out | NPU only: the first acts on a property of the compute DSP that the port's NPU module sets |
| gunyah-* (7 files) | left out | Virtual machines |
| support-goodix-samsung-fod, synthesize-goodix-fod-press, cleanup-goodix-fod-on-suspend, retain-goodix-fod-contact-until-release | own copy 0009 | Merged with Perpetua's double tap. The functions that they add or change are equal to the port's |
| qcomtee-use-tzmem-pool, qcomtee-bridge-large-objects, qcomtee-add-spss-shared-heap | own copy 0010 | Same change. The first two replace Perpetua's own way for large objects, which cannot build as a module |
| upgrade-partial-goodix-samsung-events | left out | The port's other form of 16-byte-events |
| qcomtee-add-securefp-loader, -name-param, -probe, qcomtee-allow-admin-null-credentials | not needed | Diagnostics. The port does not build them in either |

The port's overlays (3.36 GHz CPU, 719 MHz GPU, DisplayPort sound, the UFS crypto
clock) are nodes of the built-in tree.

`patches/0011` is not from the port. Perpetua gives the GO element of an I2C read
an event of its own. The touchscreen sometimes lost a transfer with `I2C timeout`
(-110), probably because that event did not come. The patch takes the event away
again and drops the element when the read ends. The tablet runs it with K1.
**It does not help.** In use by hand on 2026-12-24: 5 timeouts in 2,388 readings with the
patch, against 12 in about 16,000 without it. They still come in pairs. Touch stops for
about a second and comes back. `tests/modules/touch_stress.c` shows none with either
kernel, so the cause is somewhere else.

`patches/0014` to `0018` are for the dock (docs/tabs9u.md, "The dock"). Compiled only. The tablet has
not run them.

| Patch | Fault that it ends |
|---|---|
| 0014 tcpm, sm5714_usbpd | The tablet feeds a dock that could feed it. Try.SNK shows Rd for 100 ms, the dock needs 412 ms, and the SM5714 reports a source only with VBUS. Now 600 ms. A device that is only a sink gets its power 0.5 s later |
| 0015 qmp-combo | A change of the pins while DisplayPort runs was lost ("delaying switch"). Now it follows when DisplayPort goes off |
| 0016 drm/edid | The YMK EM160TP-A has no 60 Hz at 2880x1800. The patch that asama has; for one monitor, so not for Perpetua |
| 0017 drm/msm/dp | An interrupt of the dock with the link down wrote registers without a clock (msm-next 316f1496d730). asama's 0019 |
| 0018 drm/msm/dp | `link training of LTTPR(s) failed`: the retimer's mode was set at HPD only. asama's 0020 |

asama's 0018 (teardown after a failed enable) is not needed: Perpetua 7.3.7 leaves the link
alone when it never came up (`msm_dp_display_disable()`, `msm_dp_display_atomic_disable()`).

`patches/0019` to `0021` are for a charger with PPS (the SM5440, up to 25 W, in place of 15 W).
Tried in a virtual machine only: `tests/pps/run.sh` runs the real `tcpm.c`, `sm5714_usbpd.c` and
`sm5440_direct.c` with fake chips and a fake charger. The tablet has not run them.

| Patch | Fault that it ends (60 W charger, 2026-12-25) |
|---|---|
| 0019 tcpm | The charger answers "Discover Identity" with Not_Supported, and TCPM took that for the answer to a power request (-95). It asked again at each contract, two each two seconds with PPS |
| 0020 sm5714_usbpd | After the charger's hard reset the chip waited for "reset done" and was deaf: 5 V without a contract. And after a port reset nobody told TCPM that the source is still there |
| 0021 sm5440 | It asked for 3400 mA, also where the source has 3000 (-22). It tried again every 30 s for ever. Now three times, then not until the next plug |

## Drivers

One driver per device. Perpetua's driver was the first choice.

| Device | Driver | Why |
|---|---|---|
| Panel ANA38407 | port | Perpetua has none |
| SM5714 charger, gauge, Type-C; SM5440 | port | Perpetua's `sm5714_fuel_gauge` does no USB PD, so no fast charging and no USB role |
| PS5169 | port, as `ps5169-gts9u` | Perpetua's driver needs a supply and an enable line that this board does not have, and has Motorola's tuning |
| Pen W90xx | port | Perpetua's `wacom_w9021` reads another report |
| Keyboard cover | port | Perpetua's `samsung-pogo-kbd` speaks the older protocol of the Tab S7 FE |
| Touch GT9916 | Perpetua, with patch 0001 | |
| Rear ultra-wide camera HI847 | Perpetua, with the port's patches | Upstream's driver knows no device tree |
| Other three cameras HI1337, focus motor DW9808 | port | Perpetua has none |
| Camera controller (CAMSS), camera bus (CCI) | Perpetua | |
| Fingerprint sensor EL721 | port | Perpetua's `tee-fp` and `fpc-qsee` are for other sensors and have another interface |
| Secure element K250A (`snvm`), secure processor (`qcom_spss`, `qcom_glink_spss`, `spcom`, `spss_utils`, `qcom_sp_hlos_heap`, `qcom_spss_irq`) | port | Perpetua has none |
| QTEE (`qcomtee`) | Perpetua, with patch 0010 | |
| Wi-Fi, Bluetooth, power sequencer | Perpetua | |
| UFS, PCIe, USB, GPU, display, audio | Perpetua, with the patches above | |

## Cameras

The nodes are those of the port, with one change. Both front cameras use the clock
MCLK4, and one device can hold its pin. In the port the main front camera holds it
and starts first, because all its drivers are built in. Here they are modules, and
the ultra-wide camera would start first and find no clock. So the camera clock
controller holds the pin (`&camcc` in the DTS). Both front cameras work so.

`tabs9u-cameras` loads the drivers 40 seconds after the start, once per boot, and
not again after a start that did not come back. To try again: remove
`/var/lib/tabs9u/cameras-started`, then reboot.

The kernel gives raw pictures only. `modules/devices/tabs9u/_lib/tabs9u/camera` makes cameras of them, as on
asama. **All four give a picture on the tablet** (2026-12-24, `tabs9u-camera-test` in a dark
room): in `braun`, as webcams, in PipeWire and in Chromium. The 52 raw nodes are closed to
the user. Not looked at yet, because the room was dark: colours, sharpness, focus and if the
pictures are upright. Denial's Camera app and its photos are not tried either.

| For | What |
|---|---|
| Denial's Camera app | `braun`, Phonewave's camera service. It owns the camera hardware: exposure, white balance, focus, photos. The app talks only to `braun` |
| Chromium and every other app | `braun-loopback` writes the four cameras to the webcams `/dev/video40` to `43` (`v4l2loopback`): Front camera, Back camera, Front ultrawide camera, Back ultrawide camera. PipeWire offers the same four |

* One camera runs at a time, because the hardware route is shared. The app that opens one
  last gets it, and the other app sees black.
* Nothing runs while no app reads. `braun` starts at the first call.
* The tablet has three HI1337, and two of them have the address 0x21 on different buses.
  `braun-same-address.patch` gives them different names.
* `calibration/` says which camera is which. `rotation = 0` is from the port, which found
  the pictures upright in landscape without the rotation of the device tree. There is no
  colour tuning yet: grey-world white balance, no matrix, no lens shading. The port has
  none either.
* Only `braun` may open the raw nodes (`msm_vfe*`, `v4l-subdev*`, `media*`): the udev rule
  `72-tabs9u-cameras.rules` takes them from the user, so no app lists them.
* The kernel is cross-built without a tree for modules. `v4l2loopback.nix` runs the
  kernel's own recipe up to the build and compiles only the module, in 2 to 4 minutes. A
  change of the kernel builds it again by itself.
* A webcam has 4 buffers and not more. PipeWire 1.6.8 asks for 4, and
  `spa_v4l2_use_buffers` goes past the end of its list when the module gives more. Then PipeWire
  crashes, with the sound. An app that asks PipeWire for less than 4 can still do that.
  The fault is in PipeWire: the loop must stop at `n_buffers`.

### Why not libcamera

The port uses `libcamera` with PipeWire's plugin and copies the four cameras to webcams
with `v4l2-relayd`. That is not here, because Denial's Camera app cannot use it, and only
one program can own the hardware. libcamera without webcams would also give Chromium the
cameras only through the camera portal, with a switch and a question to the user. The port's
way has the GPU for the picture, and `braun` uses the processor.

### Test

`tabs9u-camera-test`, as root, 60 seconds or more after the start (the drivers load late).
It needs no hands, keeps the frames in memory and prints size, mean and variance of one frame
per camera: from the sensors (`hardware`), `braun`, the webcams, PipeWire and a page in a
hidden Chromium. A dark room gives a low mean (4 to 5 on the tablet) but not a variance of 0.
Only Chromium can call it flat, because it shows very dark pixels as black. `--only
hardware,braun` takes some parts. `nix build .#checks.x86_64-linux.tabs9u-cameras` runs it
in a virtual machine with black and with noisy webcams.

## Motion sensors

Accelerometer, gyroscope, compass and ambient light belong to the audio DSP, so the
kernel has no driver for them. It has only the ways to the DSP: `fastrpc`, `qrtr`
and `qcom_pd_mapper`. The software is in `perpetua/sensors.nix`, with the versions
and patches of the port's `packaging/sensors`. They work on the tablet (2026-12-24): the
accelerometer reads 9.94 m/s² on Z, the compass answers, and the light sensor reads 0 lux in
the dark. Not tried yet: the light sensor in light, and Denial turning the screen.

| Step | Unit | What it does |
|---|---|---|
| 1 | `tabs9u-sensor-files` | At the start of each boot: copies Samsung's sensor configuration (`vendor` in `super`), the sensor registry with the calibration (`persist`) and the DSP libraries (`dsp`) to `/run/tabs9u-sensor-files`. Read only, and nothing of it is in Git or the store |
| 2 | `tabs9u-adsp` | 90 seconds after the start, as before. Its driver starts the DSP |
| 3 | `tabs9u-sensors` | udev starts it when the DSP offers `/dev/fastrpc-adsp`. It starts `tabs9u-hexagonrpcd`, waits for a reading of the accelerometer, and then starts `iio-sensor-proxy` |

* These units never start, stop or restart the DSP. `tabs9u-hexagonrpcd` runs once per
  boot, because an attach that fails can take the DSP down.
* When the tablet hangs in step 3, the next boot has the DSP but not the sensors. To
  try them again: remove `/var/lib/tabs9u/sensors-started`, then reboot.
* The DSP reads the registry only when it is complete and its times belong to the
  configuration. Otherwise it makes a new one, and hexagonrpcd cannot serve the end of
  that. So the copy keeps the times, and an incomplete registry is an error.
* The port also restarts the proxy when the interrupt `q6v5 handover` does not end.
  Perpetua turns that interrupt off after the first signal, so it cannot happen here.
* The programs are built on x86_64 with the aarch64 libraries of the system
  (`perpetua/cross.nix`), so they need no aarch64 builder.

Denial takes the rotation of the built-in screen, and the light, from
iio-sensor-proxy when `steinerd` is absent, as here. The switch for automatic
brightness in Settings asks only `steinerd`, so it can be missing.

To check it:

```
systemctl status tabs9u-sensor-files tabs9u-hexagonrpcd tabs9u-sensors iio-sensor-proxy
ssccli --sensor accelerometer --timeout 3   # flat on a table: X and Y near 0, Z about 9.8
ssccli --sensor light --timeout 3           # lux
timeout 10 monitor-sensor --all             # what Denial reads
```

## Fingerprint reader

The software is in `perpetua/fingerprint.nix`, from the port's `packaging/libfprint`
and `packaging/fingerprint-shim`. Nothing of it starts by itself, and no login asks for
a finger. On the tablet `fprintd-list` shows the reader, EgisTec EL721 (2026-12-24). The
secure start has not run, so no finger was scanned.

The kernel side is complete: every module that the port's secure start-up script
loads is here. `tabs9u-qcomtee` loads `qcomtee` 60 seconds after the start, guarded like
the cameras (7.2.9 loads it at once). The others load by name only, so
they do nothing until a service asks for them. `egis_el721` is a module too (built in
in the port), so a service must load it before it looks for `esfp0`.

| Step | What it does | Can it be undone? |
|---|---|---|
| `systemctl start tabs9u-fingerprint` | Loads the driver `egis_el721`. The reader stays without power | Yes, nothing is written |
| `fprintd-list simon` | fprintd reads the name of the reader from `/sys` and lists it | Yes, the secure world is not used |
| `systemctl start tabs9u-fingerprint-secure` | Starts the secure processor, loads Samsung's signed applications and reads the keys that a scan needs | **Not known, see below.** Refused until a person makes the file `/var/lib/tabs9u/fingerprint-secure-allowed` |
| `fprintd-enroll` | Saves a finger, encrypted, in `/var/lib/fprint` | Needs the step before |

Until the secure start is ready, fprintd cannot open `/dev/tee0`, so a scan that somebody
asks for by mistake fails before it reaches the secure world.

### What the secure start writes

Read in the port's source and in the programs of this tablet's Android (X910XXS5CYG1),
2026-12-24. "Not possible" is for this software only.

| Storage | Written? | Reason |
|---|---|---|
| RPMB (the protected part of the UFS) | Not possible | The secure world reaches it only through a helper in Android (`qseecomd`). Nobody here is that helper: the only one that is registered is for the interrupt of the secure processor |
| Secure element K250A | No | The software sends five commands: open, select, random number, get, get the rest. There is no put |
| Partitions of Android | No | All are mounted read only. The daemon's storage is a copy on the root filesystem |
| Fuse "IAR" of the secure processor | No | `spdaemon` does not contain a call to the function that sets it (`iar_activate`), and `persist` has no IAR state from Android |
| Counters of the secure processor against old copies of its storage | **Not known** | They are in the processor. Its daemon knows counters in a file, in the processor and in fuses. The firmware is encrypted, so nobody can read when it moves which |

For: Samsung's Android starts the same two daemons at every start (`init.spdaemon.rc`), so
this tablet has done this step many times. Its storage in `persist` still has the date of
the factory, 2022-01-06, so those starts wrote nothing there. The port does the step at
every start of its own tablet.

Against: the port gives the processor an **empty** storage. Then it makes new partitions
there and its counters go on. Android's storage can become invalid with that, and nothing
brings the counters back. It holds keys for Android's StrongBox, not for NixOS. So
`fingerprint-files.py` gives the processor a copy of this tablet's own storage. That is
the state it knows from Android, but nobody has tried it.

So it is a decision for the owner. When Android does not have to work on this tablet
again, a loss there costs nothing.

### The secure start, when the owner agrees

1. One file is not on this tablet: Samsung's Android made it in `userdata`, which is
   erased. Take `egoptbds.dat` from `ubuntu-gts9u-fingerprint-firmware_1.1_all.deb` in the
   port's release ZIP and put it into `/lib/firmware/gts9u/fingerprint/`. It is private
   material like the other firmware.
2. `touch /var/lib/tabs9u/fingerprint-secure-allowed`
3. `systemctl start tabs9u-fingerprint-secure`, once per start of the tablet. It copies the
   daemons, applications and calibration from `super`, `apnhlos` and `sec_efs`, read only.
   Right: `Secure cache verified; fingerprint service ready` within 90 seconds.
4. Never stop it. The secure world keeps memory of its processes until the tablet
   restarts. After an error read `/var/log/gts9u-fingerprint-secure` and restart.

### Can the scan work with this tablet's Android?

The port was proven on one tablet, with One UI 8. Its author says that the reader on other
tablets is not confirmed. This tablet has One UI 7 (X910XXS5CYG1). Compared by reading
both sets, 2026-12-24:

| Part | Against the port's |
|---|---|
| `sec_nvm`, `spdaemon`, `libspcom.so`, `libmdmdetect.so` | The same bytes |
| `dualfp`, the reader's application | The same code but for two checks of a length and the version number |
| `hwvault` | Some changes. The two commands that the driver uses are at the same place in the list, and the answer that it reads has the same text |
| `skeymast` | A few more checks. The part for enrolling has the same texts |
| `keymaster64`, part of the bootloader | Knows all commands of the start but `0x3121`, which is optional in the port too |
| Firmware of the secure processor, `spss1p` | Cannot be compared, the port has no copy. It also does not install it, so its author probably put it there by hand. `fingerprint-files.py` copies it |

Nothing here says that it cannot work. What reading cannot show: if the secure
processor starts, and if a scan is good with `egoptbds.dat` of another tablet.

Still missing: a test of the touch controller's part. `tabs9u-fingerprint` finds the
controller by its driver and links it to `/run/tabs9u-touch`, because the number of its
bus is another one with each kernel (13 in the port, 9 here).

### The bright spot under the finger

The sensor is a camera under the screen. The driver switches the light on only when a
program says that a white spot is on the screen at the reader (`/run/gts9u-fingerprint-ui`).

**For a first test there is a page**, not tried on the tablet:
`tabs9u-fingerprint-target page /tmp/target.html`, open it in full screen in landscape,
then run `tabs9u-fingerprint-target` as root while `fprintd-enroll simon` runs.

**Denial needs no change.** It has all of its side: the protocol
(`compositor/protocol/denial-fingerprint-v1.xml`), the picture, the darker surroundings and
the light (`compositor/src/bin/deniald/fingerprint_presentation.rs` with `illumination.rs`),
also for a panel that gets brighter as a whole, as this one does. Not built, the sizes are
estimates:

| Part | What | Size |
|---|---|---|
| Panel driver | `/dev/fp_illumination`, through which Denial switches the light. The port's driver has the light and its time limit already, as `fod_mode`. Example: Perpetua's `panel-samsung-ams643ag01-fp.h`, 254 lines | about 150 lines, a kernel build |
| A client as root | Turns the driver's request for light into Denial's `present`, and Denial's `ready` into the driver's answer. Example: Phonewave's `services/fingerprint/uff/uff-denial-presentation.c`, 341 lines | about 250 lines of C |
| `el721.c` | Must leave `fod_mode` to Denial | about 20 lines |
| `/etc/denial/fingerprint.json` | Panel 2960x1848, spot 140x140 at 2733,854, `panel_fd`, and a `dim_layer` table from the port's formula. Denial refuses a link, so `environment.etc` needs a `mode` | 1 file |

## What the virtual tablet proved

The set and root image of 2026-12-23, the one inside the ZIP
(`modules/devices/tabs9u/_lib/tabs9u/tests/vm`). The build with the UFS clock, of 2026-12-24, did not run
there. QEMU has no SM8550, so this says nothing about the
tablet's own hardware.

* `/init` finds and mounts the root, and NixOS reaches `multi-user.target` on
  7.3.7. The kernel log has no warning. Denial, `korrid` and the controller
  receiver run. The root grows after SSH is up.
* SSH over the USB link works, and only port 22 is open there. The firewall is
  connected for IPv4 and IPv6.
* The switch hook changes to 7.2.9: all four partitions are equal to the images of
  that system, and 7.2.9 starts from that disk. The hook asks for the model, which
  was set by hand there.
* The kernel uses its own tree with `tabs9u.handoff`, ABL's tree without it, and
  ABL's tree after a handoff that fails.

Two things were changed by hand in the VM to reach `multi-user.target`:

* `/etc/udev/rules.d` was made a real folder. systemd 261 compares the names of the
  rule files with their resolved names. On NixOS that folder is a link, so udevd
  reads all rules again at each check (every 3 seconds with events). That takes 0.1
  seconds on an ARM server and 3 to 7 seconds in emulation, where udev then never
  ends. 7.2.9 has the same fault.
* `syncthing` was stopped. It has no key in the VM and starts again without end.

These units fail there: syncthing, beszel-agent and tailscale-join (no secrets),
flatpak-apps (no internet) and bootvine, the picture during the boot. Its log says
that systemd did not answer in time; the same call works later. It failed only
with Perpetua, which is slower in emulation (a timer of 1000 Hz, 7.2.9 has 250).
Look if it runs on the tablet. Nothing depends on it.

When `tabs9u-panel` is killed after 60 seconds, `/var/lib/tabs9u/panel-started`
stays, and the next boot skips the panel cycle too. Then remove that file.

## Differences for the user

* The audio DSP and Wi-Fi are modules. `tabs9u-wifi` loads the second after
  `tabs9u-panel`, and `tabs9u-adsp` the first 90 seconds after the start. When one
  hangs the tablet, the next boot leaves it out. To try it again: remove
  `/var/lib/tabs9u/wifi-started` or `adsp-started`, then reboot.
* Every driver that is built in and finds a device was built in in the port too.
  Drivers that never ran on this tablet load after the root filesystem.
* No lockdown and no module signatures.
* The cameras run through `braun`, one at a time, see "Cameras".
* The motion sensors come from the audio DSP, about 100 seconds after the start, see
  "Motion sensors".
* The fingerprint reader is listed on request only, and it cannot scan yet, see
  "Fingerprint reader".
* No NPU and no Gunyah.
