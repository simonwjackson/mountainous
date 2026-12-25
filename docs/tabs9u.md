# tabs9u — SM-X910 Wi-Fi only (gts9uwifi, SM8550), host `daisen`

`tabs9u` is the hardware: the layer, `modules/devices/tabs9u/_lib/tabs9u`, the packages, the checks, the
branches and the filesystem label. `daisen` is the one machine that has it: the
host file, its keys, its secrets and its network name.

daisen runs NixOS from this folder, with linux-perpetua 7.3.7. What was measured there and
what is open: `docs/tabs9u-perpetua.md`, "What is proven".

**Do not flash until the kernel, bundle checks and installer build pass.** No
fastboot boot or A/B fallback. The fleet disk installer
refuses this model. Use an unlocked tablet with working TWRP and an existing
AVB0 vbmeta (131072 bytes, flags 2). Never write vbmeta with this installer.
Back up all data, GPT, original boot set and recovery externally first. Have
matching stock firmware and Download Mode recovery ready. Unlocking can wipe
data and reduces physical security. No Magisk or Android tooling is required
on a running Android installation.

## Build and boot

The final ZIP is built **before the tablet arrives**. Nothing may need a build
after that.

* daisen is a host of the branch `main-candidate`, as all devices are (Simon, 2026-12-25). Its
  Denial and apps come from the shared module (modules/devices/denial/_session/denial/device.nix).
  The ZIP needs the enrolled host: its system gets its fleet secrets only then.
* After a late change, build again.
  The table below gives the cost.
* Rakku and Unzen do not know daisen yet: `serversKnow` in modules/hosts/daisen.nix says why and what
  removes it. Until then Opensky and pi on daisen get no answer from the AI gateway, Beszel does not
  watch it, and Unzen sends it no app updates.
* `checks.x86_64-linux.daisen-secret-keys` compares every secret of daisen with
  the key names in its file. Run it before each deploy.

On Zao use configured builders only. Run these separately, stopping on failure:

```
for c in scripts build bundle installer hook; do timeout 30m nix build .#checks.x86_64-linux.tabs9u-$c || break; done
timeout 4h nix build .#tabs9u-kernel
timeout 30m nix build .#checks.x86_64-linux.tabs9u-images
timeout 10m nix build .#tabs9u-images
# Of the enrolled host only:
timeout 4h nix build .#tabs9u-rootfs
timeout 2h nix build .#tabs9u-installer -o tabs9u-erase-userdata.zip
```

A late change builds only what follows from it. The system has 13.2 GiB. Times
are from aka under load, with 5 to 6 GiB of test data:

| Change | Builds again | Cost |
|---|---|---|
| docs, tests | nothing | none |
| `update-binary` | the ZIP | it copies the compressed root (2 s to append, 8 s to compare) |
| `boot-set.sh`, `restore.sh`, `switch-hook.sh` | system, root image, compressed root, ZIP | no compile. They are also the switch hook in the system. Compression takes 1 to 2 minutes for 5 GiB |
| a package or a setting | that package, then the same as above | the package, plus the same |
| `init`, `images.nix`, `check-bundle.py` | boot images, then the same as above | the same, plus minutes for the images |
| `kernel.nix` or a port input | kernel, then the same as above | hours |

The pinned Ubuntu port v2.1.0 supplies Linux 7.2.9 preparation, the older
bootable DTS and PCIe layout, PM recovery and the Android v4 packer. Keep
modules together with that build: the key is generated during compilation,
not imported from Ubuntu. Do not install modules from another build.

`tabs9u-images` fails when the DTB in `vendor_boot` is not
`613b3bb7729d55d1c60aaeda348a098163b79aed1efbf24cdcc582ff0d58ccc4`. That is the
only DTB that has started on the hardware: ABL resets on any DTB with another
structure, before Linux can log. Do not replace the hash to make a build pass.

The first five checks need no kernel and no device. They run the installer,
`restore.sh` and the switch hook on a tablet of plain files, with the shells of
TWRP and only the commands that `TWRP-gts9u-V2.img` has.

| PARTLABEL | bytes incl. footer | ABL payload |
|---|---:|---|
| boot | 100663296 | Image.gz + appended DTB |
| init_boot | 8388608 | legacy LZ4 newc with static BusyBox, not a full NixOS initrd |
| vendor_boot | 100663296 | authoritative DTB, cmdline, bootconfig and empty platform fragment |
| dtbo | 16777216 | deliberate non-table to avoid downstream overlay selection |

The minimal init mounts the ext4 label `TABS9U_ROOT` and starts the system
profile. Keep only one filesystem with this label. The hook has no root
partition argument. It checks both the board compatible and SM-X910. The
bootloader knows the model, but its bootconfig has a key twice, so the kernel drops
all of it (`Value is redefined at 191`) and `/proc/bootconfig` is empty with both
kernels. So the installer writes the model that TWRP reads from the bootloader into
`/var/lib/tabs9u/model`. The hook takes the bootconfig, the command line, then that
file. An absent model is a refusal, not permission to guess: the device tree is ours
and says gts9uwifi on every model. With that file the hook works on the tablet: it wrote
the boot sets of 2026-12-24.

## Private material (not in the store, caches, repo or ZIP)

From a trusted copy of the port release ZIP's root filesystem and firmware
overlay, copy the following paths relative to `usr/lib/firmware/` to a
private `firmware/` directory. Use complete, dereferenced files. See the
port's `scripts/stage-release-firmware.py`. No release fixture was available
for enumerating the variable ADSP segment numbers; take **every** matching
file, not a guessed consecutive range.

* GPU: `qcom/a740_zap.mdt`, `qcom/a740_zap.b00`, `.b01`, `.b02` (same stem),
  `qcom/a740_sqe.fw`, `qcom/gmu_gen70200.bin`.
* ADSP/audio: `qcom/sm8550/adsp*` including `adsp.mdt`, `adsp_dtb.mdt` and
  all their `.bNN` segments (also from Samsung `apnhlos`), `cdspr.jsn` and
  `Samsung-Galaxy-Tab-S9-Ultra-tplg.bin` in that directory. Do not raise
  speaker gain or enable uncalibrated protection. Optional release files:
  `cs35l45-dsp1-spk-prot.bin`, `cs35l45-dsp1-spk-prot-calib.bin`,
  `cs35l45-dsp1-spk-prot.wmfw` at firmware root.
* Wi-Fi: `ath12k/WCN7850/hw2.0/{amss.bin,m3.bin,board-2.bin,board.bin,regdb.bin}`;
  retain the QRD ELF wrapper. Bluetooth: `qca/hmtbtfw20.tlv`, `qca/hmtnv20.b21`.
  The address helper reads this tablet's `bluetooth/bt_addr` from EFS
  read-only after bluetoothd. Optional keyboard: `keyboard_stm/stm32_gts9family.bin`.

## Installation once the device is available

The default ZIP explicitly **erases userdata**, including Android data and
internal storage, even if linuxroot exists. Samsung's GPT stays unchanged.
For an **already split** tablet only, explicitly build `.#tabs9u-installer-linuxroot`
with output name `tabs9u-erase-linuxroot.zip` instead. That ZIP erases only
linuxroot plus the same four boot partitions. Neither ZIP creates partitions,
falls back to another target, or installs an Android switcher. Each ZIP refuses
when the other partition already has a root with the label `TABS9U_ROOT`, because
init stops when it finds two.

1. Take the finished ZIP of `main-candidate` (see Build and boot). Build nothing now.
2. Verify the ZIP hash against the built file. Copy the actual ZIP, not its
   symlink, to the top of a microSD card with one exFAT partition and room for
   a 216 MiB backup. No sideload, internal storage or USB stick: the installer
   accepts only a medium of type SD. (This SD slot reports `removable=0`.)
3. In trusted TWRP, transfer the private files to tmpfs only. Check that the
   key matches deploy/known_hosts. Open Install and select Micro SD card as the
   storage, because TWRP mounts internal storage again while it is selected.
   Then unmount the target, which TWRP mounts at two paths. The installer
   refuses a mounted target and names the paths.

   ```
   adb push ~/.local/share/mountainous/hostkeys/daisen/ssh_host_ed25519_key /tmp/ssh_host_ed25519_key
   adb push firmware /tmp/firmware
   adb shell 'umount /sdcard; umount /data'
   ```

4. Select the named ZIP in TWRP Install. It erases without another question.
   Before the first write it checks the model, the card, the size and state of
   the target, vbmeta, all four boot partitions, the key, the firmware and its
   room in the new root, and each hash in the ZIP. It saves the current boot set
   on the card, writes the root, reads it back, runs `e2fsck`, adds the private
   files and then replaces the boot set. Keep the card. After an error TWRP shows
   the reason, `STOPPED while ...` and two facts. Act on both:

   | Boot set | Meaning | Do |
   |---|---|---|
   | `The boot set was not changed.` | the old one | see the next table |
   | `previous set restored` | the old one, written again and read back | see the next table |
   | `The tablet has the new boot set.` or `The new boot set is complete.` | the new one | see the next table |
   | `MIXED BOOT SET. DO NOT REBOOT.` | this run or an earlier one left a mix | stay in TWRP. Run this ZIP again, or the printed `restore.sh` command |

   | Target | Meaning | Do |
   |---|---|---|
   | `... was not erased.` | the old system is there | correct the reason, run the ZIP again |
   | `... is already erased` | no old system | stay in TWRP, correct the reason, run the ZIP again |

   A reboot is safe only with `... was not erased.` and a boot set that is not mixed.

5. On first boot check root growth and Nix registration. Connect USB, use DHCP
   or 10.42.91.2/24 and `ssh -F /dev/null -o HostKeyAlias=daisen -o UserKnownHostsFile=deploy/known_hosts root@10.42.91.1`.
   Check `journalctl -b -u tabs9u-panel -u usb-gadget -u sshd`, `findmnt /`,
   `uname -r`, `dmesg`, `nmcli`, Bluetooth and `wpctl status`. Denial on tty1
   waits for the diagnostic platform cycle. Sleep: docs/tabs9u-perpetua.md, "Sleep".
6. When this works, let the servers know daisen (`serversKnow`, modules/hosts/daisen.nix).

## Update and recover

A tablet from a ZIP of before 2026-12-24 has no `/var/lib/tabs9u/model`, and the hook
refuses each switch to another kernel. Add it once from TWRP, with `adb shell`:

```
getprop ro.boot.em.model        # must say SM-X910. If not, stop here
umount /sdcard; umount /data    # an error here is no problem
mkdir -p /tmp/root
mount -t ext4 /dev/block/by-name/userdata /tmp/root
mkdir -p /tmp/root/var/lib/tabs9u
getprop ro.boot.em.model > /tmp/root/var/lib/tabs9u/model
cat /tmp/root/var/lib/tabs9u/model
umount /tmp/root
```

Before changing generations record the system profile link and copy the last
working boot set off-device. Keep the previous generation. `.#daisen` is
the system that the tablet runs, with linux-perpetua (the package `tabs9u-perpetua-system` is the same
one). From a configured builder client use
`NIX_SSHOPTS='-F /dev/null' nixos-rebuild boot --flake .#daisen --target-host root@daisen`.
Through `systemd-run`, pass PATH on (`-E PATH="$PATH"`), as docs/asama.md says.
The boot hook also runs on switch. It writes nothing when the four partitions
already match. Otherwise it saves the current set in
`/var/lib/tabs9u/tabs9u-boot-<epoch>/` and keeps the newest three. Copy that
directory to the card before reboot. Never mix generations.

When the hook fails, NixOS has already moved the system profile. The hook puts
the old boot set back and prints the `nix-env ... --switch-generation N` command
that puts the matching profile back, with the booted generation first. Run it
before any reboot. When no installed system belongs to the boot set, it warns and
prints two commands that go back to the booted system and write its own set.

### A trial start that needs no hands

Before a restart into a system that nobody has started yet: `touch /var/lib/tabs9u/trial`.

* At the start `tabs9u-trial` sets byte 0 of the partition `param` to 02. That is the flag of
  Samsung's bootloader for the recovery, and it stays until the byte is 00 again. So when the system crashes or hangs and the tablet
  restarts, it lands in TWRP, where adb answers.
* After 5 minutes `tabs9u-trial-passed` sets the byte to 00 again and removes the file. It
  does that only when sshd runs and the root can be written.
* `modules/devices/tabs9u/_lib/tabs9u/param-boot.sh show`, `recovery` or `normal` does the same by hand. It writes
  only this byte, and only over 00 or 02.
* It says nothing about the screen. When the system runs but Denial does not come up, the trial
  passes all the same after 5 minutes: SSH answers, and the way back is a generation by hand.
* From TWRP `~/gts9u/bin/rescue.sh` puts back the last good boot set and its generation,
  sets the byte to 00 and restarts.

Proven on the tablet, 2026-12-24: a crash on purpose, then TWRP, then `rescue.sh`, then the
last good system. Not covered: a kernel that dies before systemd starts, and a system that
hangs without a restart.

### Boot sets

There is no atomic slot change. Each saved set has its own `restore.sh`. It uses
the same checks as the installer: model, hashes, vbmeta, sizes, read-only and
mounted partitions. It also checks its own scripts and takes the lock of the
switch hook. It writes only what differs and reads it back. In TWRP:

```
adb shell bash /external_sd/tabs9u-boot-<epoch>/restore.sh
```

As root on the running tablet: `bash /var/lib/tabs9u/tabs9u-boot-<epoch>/restore.sh`.
For a Nix rollback from TWRP also mount the root and point
`nix/var/nix/profiles/system` to the `system-N-link` whose `tabs9u-images/SHA256SUMS`
has the same four image hashes.

An interrupted write leaves the file `unfinished` beside the saved sets. It names
the set to restore, and every later run says `MIXED` until a complete set is
written and read back. The scripts also remove it when the partitions already
have a saved set or the set of the booted system. Delete it by hand only after
you wrote a complete set in another way, for example with Odin. A mixed set from
the hook has its marker on the root, which TWRP does not see: run its `restore.sh`
before you start an installer ZIP.

Restoring Android boot images cannot recover erased userdata. Use external
backups and matching stock recovery if needed. No PIT changes for a whole-tablet install.

## The dock

`modules/devices/tabs9u/_lib/tabs9u/dock.nix` starts `tabs9u-dock.service` when a partner comes to the USB-C port and
when a monitor comes or goes. One pass, `modules/devices/tabs9u/_lib/tabs9u/dock/dock.sh`, does two steps in this order.

1. **Power.** A dock with its own supply can come up as a sink, and then the tablet feeds it. The
   tablet asks for a power role swap. "Wait" means that the dock has power, so the port shows
   itself as a sink (`port_type`) until a contract comes, and is dual again. A refusal means a hub
   without a supply, which stays as it is. Nothing within 8 s: dual again, and no second try
   until the cable comes out.
2. **Lanes.** The connector has four fast lanes. Pins D give two to the monitor and two to USB 3:
   the default (Simon, 2026-12-24). Pins C give all four to the monitor. With C the kernel keeps
   the devices of USB 3, dead, beside their copies on USB 2, so they are removed; back in D the
   port is switched off and on, or they do not return. When no picture comes, the old pins come back.

`sudo tabs9u-dock monitor` chooses C and `sudo tabs9u-dock usb` D, at once and from then on
(`/var/lib/tabs9u/dock-lanes`). `tabs9u-dock` alone shows the state. Simon's monitor (2880x1800)
has 50 Hz with D, and 60 Hz with `patches/0016`. With C it has 100 and 120 Hz and the dock's disks and
network have USB 2 speed. 120 Hz failed in link training on 2026-12-24 (`patches/0018`).

* The first step resets the port: every USB device goes and comes back within 6 s. The second takes
  the picture away for about 10 s. Neither happens while a disk that would go is in use.
* It never runs during a sleep, and a sleep waits for it.
* Only 15 W from a dock. The charger takes 9 V at most, at Samsung's 1.66 A. The faster way (SM5440,
  about 25 W) needs a charger with PPS, and this dock offers 5, 9, 15 and 20 V only.

By hand on the tablet, 2026-12-24: both steps. The unit: against plain files only (`checks.tabs9u-dock`).

## What is proven

On the tablet, 2026-12-24, with Perpetua: the DTB and the boot set start, the root is found by
its label, the hook takes the model from its file, and storage, GPU, Denial, sound, sensors and
cameras work. `docs/tabs9u-perpetua.md` has the numbers.

Not proven, or without a record: a start after a power-off, touch by hand, the pen, the keyboard
cover, a sleep of hours, the panel's suspend cycle, signed module loading (only 7.2.9 has signatures), the
USB host role, nested Korri, a paired Bluetooth device and the speed of charging. Seen on the
tablet, 2026-12-23/24: the root grew to 220 GB, the network over USB and Wi-Fi, and a Bluetooth
scan that found six devices. No claim of
speaker calibration.

Built-in drivers may probe before `/lib/firmware` exists, especially Bluetooth, and on 7.2.9
the ADSP. No early private firmware is packed.
