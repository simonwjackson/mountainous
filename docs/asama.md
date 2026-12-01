# Asama

`asama` is Simon's Nubia RedMagic 11 Pro, NX809J: Snapdragon 8 Elite Gen 5
(SM8850, Kaanapali), 24 GB RAM, 1 TB UFS, a 1216×2688 panel. It runs NixOS with
the Denial shell, dual-booted with Android. Brought up 2026-11-30 as `tsurugi`
from korri; moved here 2026-12-01. The config is `modules/hosts/asama.nix`,
`modules/nx809j.nix` and `lib/nx809j/` (its READMEs hold the details).

**Never use the fleet installer.** It delegates partitioning to disko, and the
UFS holds modem state, calibration and boot firmware. The installer refuses
`asama` (`checks.install-refuses-asama`). Change the running phone with a
closure copied to it and `switch-to-configuration`.

## Boot

ABL (`abl_a`, official 11.0.18MR1_GB, unlocked) → the Canoe boot manager in
`efisp` (BDS patched so its files live on the `esp` partition) → Canoe's
`linux` entry: `EFI/BOOT/BOOTAA64.EFI` on `esp`, the Mu-Silicium dispatcher →
Mu-Silicium → systemd-boot → the kernel. Hold Volume Up at power-on for
Canoe's menu (Android, recovery, fastboot).

| LUN 0 partition | What |
|---|---|
| `userdata` | Android, 64 GiB |
| `esp` (1 GiB, FAT32, 4096-byte sectors) | Canoe's root, the dispatcher, Mu, systemd-boot, `asama/` and `loader/` |
| `linux` (~886 GiB, ext4) | `/` |

There is one boot entry, `loader/entries/asama.conf`, written by
`nx809j-esp-install` (the `boot.loader.external` hook). It writes the new
entry and the `default` line before it removes another host's entry, so the
ESP always has a bootable default. A kernel or initrd that does not boot is
recovered from Canoe's menu (Android) and an ESP image written over EDL from
zao (`~/code/sandbox/nx809j-denial-vm`, `edl-write-guarded.sh`).

Never written by any tool: `abl_b`, `xbl*`, `persist`, `modemst*`, `fsg`,
`fsc`, `fs_bkup`, `ztecfg`, `devinfo`; slot b is never made active.

## Deploy

The phone does not compile (`max-jobs = 0`). From zao, build the toplevel
(it offloads to fuji), copy it, switch:

```sh
top=$(nix build --no-link --print-out-paths .#nixosConfigurations.asama.config.system.build.toplevel)
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@asama "$top"
ssh -F /dev/null root@asama "nix-env -p /nix/var/nix/profiles/system --set $top && $top/bin/switch-to-configuration switch"
```

Use `boot` and a reboot with the USB cable in when the kernel or initrd
changes. The USB lifeline (RNDIS) answers at 172.16.42.1.

## Private files

The phone's own firmware, its `uefi_a`, ABL, vbmeta and GPT listing enter the
store by hash (`requireFile`) on the build host; `lib/nx809j/README.md` says
how to stage them. They are unfree. The system closure carries the firmware,
so no asama closure and no `nx809j-*` package may go to a binary cache.
Mountainous pushes to none; the nix-extras CI builds only its own list.

## Layers and what is not here yet

`asama` is not enrolled (no fleet secrets) and takes only `base` and `nx809j`.
`phone` and `denial` assume the Korri product and Denial built from source
(x86_64 only); `nx809j` carries Denial's own aarch64 packages.
`desktop-shared` (Plymouth) would change the initrd: a later, cable-in step.

Not working yet: auto-rotation (the accelerometer is behind the sensor hub),
deep suspend, haptics, fingerprint, cameras. Denial runs with
`DENIAL_NO_VULKAN=1`: Impeller's Vulkan path crashes in turnip on the Adreno
840.

## Design guest

`asama-vm` uses Denial's mobile profile. Only the guest enables the implicit
scanout patch and uses a QEMU with the Vulkan loader on its search path.
From this checkout on Zao:

```sh
vm=$(scripts/asama-vm/build.sh)
scripts/asama-vm/run-on-myoko.sh "$vm"
```

The VM has its own disk image under `~/asama-vm` on Myoko. The SSH port is
on Myoko's loopback only. Do not enroll the design guest or give it
a fleet decryption key.
