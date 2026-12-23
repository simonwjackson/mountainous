# linux-perpetua on the Galaxy Tab S9 Ultra (tabs9u, host `daisen`)

The tablet has two kernels. `mountainous.tabs9u.kernel` selects one:

| Value | Kernel | Source |
|---|---|---|
| `"port"` (default) | Linux 7.2.9 | `lib/tabs9u/kernel.nix`, the gts9u Ubuntu port |
| `"perpetua"` | linux-perpetua 7.3.7 | `lib/tabs9u/perpetua.nix`, the source that asama pins through `nixos-nx809j` |

**Not proven on the hardware.** The rest of `docs/tabs9u.md` stays true for both.

## How it boots

Samsung's ABL resets on every DTB except one (sha256 `613b3bb7…58ccc4`). So ABL
still gets that DTB. Perpetua has its own tree built in and replaces ABL's tree
before it uses it (`ARM64_FDT_HANDOFF`):

| Partition | Contents | Against the 7.2.9 set |
|---|---|---|
| boot | Perpetua's Image.gz, then the proven DTB | another kernel |
| init_boot | `lib/tabs9u/init` with busybox | same bytes |
| vendor_boot | proven DTB, command line, bootconfig | one more word: `tabs9u.handoff` |
| dtbo | not a DT table | same bytes |

From ABL's tree the kernel takes the memory map, the reservations and the
ramdisk. The ramdisk also carries bootconfig, so `/proc/bootconfig` has the
model and the switch hook works. The command line comes from the built-in tree.
ABL's `console=null` does not reach the kernel. A word of vendor_boot is kept
only when `keep-bootargs` in the DTS names it.

* Without `tabs9u.handoff` in vendor_boot the same kernel runs on ABL's tree.
* When the handoff fails, the kernel also goes on with ABL's tree
  (`patches/0006`). Perpetua itself would stop there without a message.

Both were seen in QEMU with this kernel and the proven DTB. The kernel stops there
soon after, because QEMU has no SM8550.

`check-handoff.sh` runs the kernel's own handoff code on the build host with the
proven DTB, and `compare-dtb.py` compares the two trees. The boot images do not
build when either one fails. `differences.txt` gives a reason for each
difference. A voltage outside the port's range cannot have an exception.

## Build

On aka, as `~/gts9u/PREP.md` says:

```
nix build .#tabs9u-perpetua-kernel     # the kernel, 27 to 33 minutes
nix build .#tabs9u-perpetua-system     # the whole system
nix build .#tabs9u-perpetua-sets       # finished boot sets, see below
nix build .#checks.x86_64-linux.tabs9u-perpetua-images
nix build .#tabs9u-perpetua-installer  # ZIP; needs enrolled = true
```

After a small change use the warm tree on aka instead. `warm.sh OUTPUT_DIR` in
`lib/tabs9u/perpetua` gives a boot set and the modules in about 1 minute. A clean
build has the final word.

## Try it

**From the running tablet** (the 7.2.9 system). Copy the finished system, make it
the next generation, restart:

```
nix copy --no-check-sigs --to ssh://root@TABLET SYSTEM
ssh root@TABLET 'nix-env -p /nix/var/nix/profiles/system --set SYSTEM && SYSTEM/bin/switch-to-configuration boot && reboot'
```

The switch hook writes the four partitions and keeps the old set in
`/var/lib/tabs9u`.

**From TWRP, with the 7.2.9 system installed.** This changes only the kernel. The
system stays the 7.2.9 one, so it runs the suspend cycle and loads the audio DSP
without waiting. Copy `boot-sets/` and `modules/` of `tabs9u-perpetua-sets` into
the flashing kit, then:

```
~/gts9u/bin/push-boot-set.sh perpetua
```

It puts the modules into `/lib/modules` of the root and writes the four images.
`push-boot-set.sh normal` goes back.

**From TWRP, without a working system:** install the Perpetua ZIP as
`docs/tabs9u.md` describes. It erases userdata. It has both systems: Perpetua is
generation 2 and starts, 7.2.9 is generation 1.

## Go back to 7.2.9

* The tablet runs: `nix-env -p /nix/var/nix/profiles/system --switch-generation N`,
  then `/nix/var/nix/profiles/system/bin/switch-to-configuration boot`, then
  reboot. N is 1 after the Perpetua ZIP.
* The tablet does not start: in TWRP run `restore.sh` of the saved 7.2.9 set and
  point `nix/var/nix/profiles/system` of the root to the link of that
  generation. Both must change together: a system has modules for one kernel.

## When the first boot fails

`tabs9u-perpetua-sets` has one folder per case in `boot-sets/`. `bash
FOLDER/restore.sh` in TWRP writes it. All folders start the same system with the same kernel. Read
`/proc/last_kmsg` in TWRP first.

| What you see | Set | What it changes |
|---|---|---|
| Nothing, or a reset, and no Linux text in last_kmsg | `perpetua-abl-tree` | The kernel keeps ABL's tree, the one that 7.2.9 runs on |
| Linux text that ends early | `perpetua-loud` | Names each driver as it starts |
| The system stops or the root turns read-only at `tabs9u-panel` | `perpetua-no-cycle` | No suspend cycle. The panel stays dark; use SSH over USB |

## The panel after a cold boot

The port's kernel finds the panel's controller dead (ID `00 00 00`) until one
suspend cycle restarts the display hardware. Perpetua switches that hardware off
and on once on every SM8550, for the same kind of fault on another device. It is
not known if that is enough here. `tabs9u-panel` looks at the ID and runs the
suspend cycle only when it is wrong. The cycle also suspends the UFS, and a
failure there loses the root filesystem. To run the cycle by hand, for a panel
that answers but stays dark: `tabs9u-panel-cycle`.

The port's DisplayPort driver waits for the end of a first suspend. When the cycle
is not necessary, `tabs9u-panel` uses the kernel's `freezer` test for that. It
stops the processes for a moment and suspends no device. With the set
`perpetua-no-cycle` DisplayPort stays off.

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
| support-samsung-goodix-16-byte-events, suppress-goodix-touch-while-spen-hovering | own copy 0001 | Merged with Perpetua's double tap |
| expose-separate-gpu-kms-resources | own copy 0002 | Same change |
| unpark-pcie0-pipe-mux | own copy 0003 | Same change |
| ipcc-mask-summary-during-suspend | own copy 0004 | Same change |
| add-gts9uwifi-dtb | own copy 0005 | With the Kconfig entries |
| build-wcn-pcie-providers-in | not needed | Perpetua's Kconfig offers the option; `kernel.config` sets it |
| wcn7850-pwrseq-cold-reset-aop | not needed | Perpetua resets WLAN and sends the strings itself (`qcom,aoss-pdc-config`) |
| qcom-geni-cancel-before-abort | not needed | Perpetua cancels first |
| qcom-q6v5-mask-completed-handover-irq | not needed | Perpetua turns the interrupt off after the first signal |
| msm-adreno-bound-fault-coredump-wait | not needed | Perpetua has the same limit of 1 second |
| msm-dpu-reassign-resources-with-encoder | not needed | Perpetua keeps the resources of a colour change |
| arm-topology-use-boost-frequency-reference | not needed | Perpetua uses `max_table_freq` |
| ipcc-reserve-gts9u-runtime-channels, qcom-early-glink-prepare, qcom-glink-early-tx-intent, qcom-pas-opt-out-auto-boot, qcom-pas-handover-grace | not needed | For DSP nodes that the port creates at run time |
| cpufreq-recompute-software-boost-limit | left out | Matters only after CPU boost is turned off again |
| arm64-report-soc-marketing-name | left out | Text in /proc/cpuinfo |
| ignore-console-null | left out | The port does not apply it. The handoff drops `console=null` |
| fastrpc-publish-after-session-init, fastrpc-publish-first-session | left out | Sensors; NixOS has no sensor service for them yet |
| fastrpc-prepared-cdsp-module, …-7.2.8 | left out | NPU |
| gunyah-* (7 files) | left out | Virtual machines |
| hi847-add-devicetree-power, hi847-libcamera-compliance | left out | Cameras |
| support-goodix-samsung-fod, synthesize-goodix-fod-press, cleanup-goodix-fod-on-suspend, retain-goodix-fod-contact-until-release | left out | Fingerprint |
| upgrade-partial-goodix-samsung-events | left out | The port's other form of 16-byte-events |
| qcomtee-* (7 files) | left out | Fingerprint |

The port's overlays (3.36 GHz CPU, 719 MHz GPU, DisplayPort sound) are nodes of
the built-in tree. The overlay for the UFS crypto clock is left out: without it
UFS reads at most about 300 MB/s, and the UFS node stays the proven one.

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
| Wi-Fi, Bluetooth, power sequencer | Perpetua | |
| UFS, PCIe, USB, GPU, display, audio | Perpetua, with the patches above | |

## What the virtual tablet proved

The final set and root image (the one inside the ZIP), on 2026-12-23
(`lib/tabs9u/tests/vm`). QEMU has no SM8550, so this says nothing about the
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
* No fingerprint, cameras, NPU, Gunyah or sensors.
