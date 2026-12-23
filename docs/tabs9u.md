# tabs9u — SM-X910 Wi-Fi only (gts9uwifi, SM8550)

**Not yet proven. Do not flash until the kernel, bundle checks and installer
build pass.** No fastboot boot or A/B fallback. The fleet disk installer
refuses this model. Use an unlocked tablet with working TWRP and an existing
AVB0 vbmeta (131072 bytes, flags 2). Never write vbmeta with this installer.
Back up all data, GPT, original boot set and recovery externally first. Have
matching stock firmware and Download Mode recovery ready. Unlocking can wipe
data and reduces physical security. No Magisk or Android tooling is required
on a running Android installation.

## Build and boot

On Zao use configured builders only. Run these separately, stopping on failure:

```
timeout 4h nix build .#tabs9u-kernel
timeout 30m nix build .#checks.x86_64-linux.tabs9u-images
timeout 10m nix build .#tabs9u-images
timeout 4h nix build .#tabs9u-rootfs
timeout 2h nix build .#tabs9u-installer -o tabs9u-erase-userdata.zip
```

The pinned Ubuntu port v2.1.0 supplies Linux 7.2.9 preparation, the older
bootable DTS and PCIe layout, PM recovery and the Android v4 packer. Keep
modules together with that build: the key is generated during compilation,
not imported from Ubuntu. Do not install modules from another build.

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
falls back to another target, or installs an Android switcher.

1. Verify the ZIP hash against the built file. Copy the actual ZIP, not its
   symlink, to the top of a directly mounted removable microSD with large-file
   support and room for a 216 MiB backup. No sideload, internal storage or
   emulated paths. Confirm TWRP supports ZIP64, pipefail, cmp, blockdev,
   large head counts, unzip streams, ext4 and the mount paths in update-binary.
2. In trusted TWRP, with the target unmounted and no dm holders, transfer
   the private files to tmpfs only. Check the key matches deploy/known_hosts.

   ```
   adb push ~/.local/share/mountainous/hostkeys/tabs9u/ssh_host_ed25519_key /tmp/ssh_host_ed25519_key
   adb push firmware /tmp/firmware
   ```

3. Select the named ZIP in TWRP Install. Verify the target before confirming.
   The script prints it, checks model, device, slot, sizes, vbmeta and hashes,
   saves and compares the four current images on the card, streams the root,
   reads it back, plants private files, then replaces and compares the boot set.
   Keep the card. Do not reboot after an error until the set is known good.
4. On first boot check root growth and Nix registration. Connect USB, use DHCP
   or 10.42.91.2/24 and `ssh -F /dev/null -o HostKeyAlias=tabs9u -o UserKnownHostsFile=deploy/known_hosts root@10.42.91.1`.
   Check `journalctl -b -u tabs9u-panel -u usb-gadget -u sshd`, `findmnt /`,
   `uname -r`, `dmesg`, `nmcli`, Bluetooth and `wpctl status`. Denial on tty1
   waits for the diagnostic platform cycle. Ordinary suspend stays disabled.

## Update and recover

Before changing generations record the system profile link and copy the last
working boot set off-device. Keep the previous generation. From a configured
builder client use `NIX_SSHOPTS='-F /dev/null' nixos-rebuild boot --flake .#tabs9u --target-host root@tabs9u`.
The external boot hook also runs on switch. It saves `/var/lib/tabs9u/<epoch>/`
before writing. Copy that set to the card before reboot. Never mix generations.

There is no atomic slot change. In TWRP verify SM-X910 and the saved set with
`sha256sum -c SHA256SUMS` in its directory. Restore **all four** `.img` files
to matching by-name partitions with recovery's image writer and compare each
partition with its file. For a Nix rollback also mount the root and restore
`nix/var/nix/profiles/system` to the recorded `system-N-link` before reboot.
Restoring Android boot images cannot recover erased userdata. Use external
backups and matching stock recovery if needed. No PIT changes for a whole-tablet install.

Unproven: actual model properties, labels, recovery tool support, AVB and ABL
acceptance, DTB layout, bootconfig, initramfs size and label discovery, root
growth, signed module loading, panel/UFS recovery, USB role and SSH, touch,
GPU, Denial, nested Korri, network, charging and audio. Built-in drivers may
probe before `/lib/firmware` exists, especially Bluetooth and ADSP. No early
private firmware is packed. Verify HiFi and a real sink, not just ALSA card
presence. No claim of speaker calibration, suspend safety, or tested rollback.
