# tabs9u — SM-X910 Wi-Fi only (gts9uwifi, SM8550), host `daisen`

`tabs9u` is the hardware: the layer, `lib/tabs9u`, the packages, the checks, the
branches and the filesystem label. `daisen` is the one machine that has it: the
host file, its keys, its secrets and its network name.

**Not yet proven. Do not flash until the kernel, bundle checks and installer
build pass.** No fastboot boot or A/B fallback. The fleet disk installer
refuses this model. Use an unlocked tablet with working TWRP and an existing
AVB0 vbmeta (131072 bytes, flags 2). Never write vbmeta with this installer.
Back up all data, GPT, original boot set and recovery externally first. Have
matching stock firmware and Download Mode recovery ready. Unlocking can wipe
data and reduces physical security. No Magisk or Android tooling is required
on a running Android installation.

## Build and boot

The final ZIP is built **before the tablet arrives**. Nothing may need a build
after that.

* The branch `tabs9u-final` is `tabs9u` plus one commit: `enrolled = true` in
  `modules/hosts/daisen.nix`. Build the ZIP from it. The system in the ZIP gets
  its fleet secrets only with that commit, so the ZIP does not build without it.
* Do not land `tabs9u-final` on `cairn` before the tablet runs. Unzen deploys
  application updates to each enrolled host, and it would fail on a host that
  does not exist.
* After a late change on `tabs9u`, rebase `tabs9u-final` on it and build again.
  The table below gives the cost.
* After the first successful boot, land `tabs9u-final` on `cairn` and deploy rakku
  and unzen. The enrolment commit also gives daisen its place on the AI gateway
  of rakku (`openskyHosts` and the `pi@daisen` key). Until that deploy Opensky and
  pi on daisen get no answer from the gateway. From then on unzen updates daisen.
* `checks.x86_64-linux.daisen-secret-keys` compares every secret of daisen with
  the key names in its file. Run it on `tabs9u-final`: five of the fourteen
  secrets exist only there.

On Zao use configured builders only. Run these separately, stopping on failure:

```
for c in scripts build bundle installer hook; do timeout 30m nix build .#checks.x86_64-linux.tabs9u-$c || break; done
timeout 4h nix build .#tabs9u-kernel
timeout 30m nix build .#checks.x86_64-linux.tabs9u-images
timeout 10m nix build .#tabs9u-images
# On tabs9u-final only:
timeout 4h nix build .#tabs9u-rootfs
timeout 2h nix build .#tabs9u-installer -o tabs9u-erase-userdata.zip
```

Test every finished ZIP before it goes on a card, on aka in a user session:

```
timeout 30m nix run .#tabs9u-test-zip -- TWRP-gts9u-V2.img tabs9u-erase-userdata.zip
```

TWRP's `unzip` holds a whole member in memory before it writes it. A root in one
member of 15 GB killed it on a tablet with 12 GB, once after the erase. So the
root is in members of 256 MiB, and the ZIP build refuses a larger member. This
test reads the ZIP with TWRP's own `unzip` under a limit of 1 GiB. It first makes
a ZIP with one large member and must see it fail. The TWRP image has the sha256
`c71f230a8542d525a46131bcf036a6dc7969f228dabf61e4b2380249b2aaab40`.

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
partition argument. It checks both the board compatible and SM-X910 in
bootconfig/cmdline. An absent model is a refusal, not permission to guess.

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

1. Take the finished ZIP of `tabs9u-final` (see Build and boot). Build nothing now.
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
   waits for the diagnostic platform cycle. Ordinary suspend stays disabled.
6. When this works, land `tabs9u-final` on `cairn`, then deploy rakku and unzen.

## When a boot fails or the screen stays black

Judge by USB, not by the screen. Look at the computer for three minutes after
the start (`dmesg -w`, `lsusb -d 1d6b:0104`).

| On USB | State | Do |
|---|---|---|
| `SM-X910 NixOS` | NixOS runs | `ip addr add 10.42.91.2/24 dev <port>`, then SSH to 10.42.91.1. The address needs neither udev nor DHCP |
| `tabs9u rescue shell` | `/init` found a fault | open `/dev/ttyACM0` (115200) for a root shell. `dmesg \| grep tabs9u-init` has the reason. The storage is read-only until `blockdev --setrw` |
| nothing | Linux stopped earlier, or the port is in host mode | plug the cable in again, wait a minute, then read the logs from TWRP |

When SSH accepts the key and then seems to hang, wait three minutes. A login
asks systemd for a session, and gives up after two minutes when a stuck display
driver blocks systemd. Then the shell comes.

Read the logs in TWRP before anything else starts, because each Linux boot
writes over the kernel log. Power + Volume Down until black, then at once Power +
Volume Up with the cable in.

1. `adb exec-out cat /proc/last_kmsg > last_kmsg`: the kernel log of the last
   Linux. The kernel writes it into memory that TWRP knows, with the messages of
   `/init` (`tabs9u-init`) and of systemd until the journal starts. Only lines of
   the bootloader: Linux did not get as far as its drivers, or the bootloader
   refused the images. `/sys/fs/pstore` stays empty on this tablet.
2. The journal of all services, when `last_kmsg` shows `starting /nix/store/`:

   ```
   adb shell 'mkdir -p /tmp/r && mount -t ext4 -o ro /dev/block/by-name/userdata /tmp/r'
   adb pull /tmp/r/var/log/journal && adb shell 'ls -la /tmp/r/var/lib/tabs9u; umount /tmp/r'
   journalctl -D journal -b -o short-monotonic -p warning
   ```

   A hard stop loses at most the last 10 seconds.
3. `/var/lib/tabs9u/panel-started` or `adsp-started` on the root: the panel cycle
   or the audio DSP did not come back. The next boot leaves that step out, so
   start again and use USB. Remove the file to try the step again.

`lib/tabs9u/tests/vm` boots the finished boot set and root image in QEMU: the same
kernel, `/init`, command line, partition names, USB gadget and kernel log.

## Update and recover

Before changing generations record the system profile link and copy the last
working boot set off-device. Keep the previous generation. From a configured
builder client use `NIX_SSHOPTS='-F /dev/null' nixos-rebuild boot --flake .#daisen --target-host root@daisen`.
The boot hook also runs on switch. It writes nothing when the four partitions
already match. Otherwise it saves the current set in
`/var/lib/tabs9u/tabs9u-boot-<epoch>/` and keeps the newest three. Copy that
directory to the card before reboot. Never mix generations.

When the hook fails, NixOS has already moved the system profile. The hook puts
the old boot set back and prints the `nix-env ... --switch-generation N` command
that puts the matching profile back, with the booted generation first. Run it
before any reboot. When no installed system belongs to the boot set, it warns and
prints two commands that go back to the booted system and write its own set.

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

Unproven: labels, the model properties on this tablet, AVB and ABL
acceptance, DTB layout, bootconfig, initramfs size and label discovery, root
growth, signed module loading, panel/UFS recovery, USB role and SSH, touch,
GPU, Denial, nested Korri, network, charging and audio. Built-in drivers may
probe before `/lib/firmware` exists, especially Bluetooth and ADSP. No early
private firmware is packed. Verify HiFi and a real sink, not just ALSA card
presence. No claim of speaker calibration, suspend safety, or tested rollback.
