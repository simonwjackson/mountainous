# Nubia RedMagic 11 Pro (NX809J, SM8850 "Kaanapali"): boot chain

> Moved from korri `nix/devices/nx809j` (last there at 03b7365c2) on
> 2026-12-01. The host is now `asama` in mountainous (modules/hosts/asama.nix,
> modules/nx809j.nix, docs/asama.md); "tsurugi" below is its bring-up name.
> Staging paths under `~/.local/state/korri/` on zao still hold the files.

This directory builds the boot chain of **tsurugi**, the NX809J running NixOS
from its own UFS: kernel, Mu-Silicium, the Canoe boot manager, the one LUN 0
partition-table change, and the images for the new partitions. The console
system itself (`nixosConfigurations.tsurugi-console`) lives in `system/`.

Everything here builds on the x86_64 build host (aka through zao's builders).
**Nothing here writes to the phone.** The parent session flashes, later, with
the commands at the end.

| Directory | What |
| --- | --- |
| `kernel/` | Reixo0/linux `nx809j` (8ad4fba, linux-next 20261022 + the port's patches), arm64 `defconfig` + the port's `configs/nx809j.config`, built with LLVM (`LLVM=1`) as the port's `scripts/build.sh` |
| `esp/` | Mu-Silicium for the NX809J (`MU.fd`, `Mu-nx809j.img`), the ESP dispatcher, the ESP layout, `nx809j-boot-default` |
| `canoe/` | Canoe BDS 7.0.11 with the port's large font and our **esp boot root** patch, the efisp image, the managed Android loader built from the phone's own ABL, `canoe.cfg` |
| `gpt/` | `nx809j-gpt`: the LUN 0 change, its refusals, and a check on a synthetic copy of the real table |
| `images/` | `esp.img` (FAT32, label `esp`) and `rootfs.img` (ext4, label `linux`) from `tsurugi-console` |
| `inputs.nix` | the phone's own files, by hash (never in git) |
| `sources.nix` | the pinned public sources, all flake inputs (`nx809j-*` in `flake.nix`) except the Mu-Silicium submodules |
| `boot.nix` | composes all of it; the flake imports it as `nx809jBoot` |

## asama's kernel patches

`kernel/patches/`, applied after the port's tree (`kernel/default.nix`,
`asamaPatches`), and `kernel/asama.config`, merged after the port's config.
`kernel/check-thermal-dtb.sh` checks the built board DTB.

| Patches | What |
| --- | --- |
| 0001–0011 | PMIC5 Gen4 ADC (v2 series) and the case, crystal and camera-flash thermistors as thermal zones |
| 0012 | The heat policy: stock's CPU and GPU steps on the case temperature, the fan by case temperature, a 90 °C fan backstop (`docs/decisions/asama-heat.md`) |
| 0013 | `drm/edid`: 2880x1800 at 60 Hz for the dock's YMK EM160TP-A, which lists that size only at 50/100/120 Hz |
| 0014 | Panel: a wake from the always-on picture leaves idle mode fully (`panel_raydium_rm692h5.idle_exit`: 0 exit only, 1 also resend the refresh rate, 2 reinitialize, the default) |
| `asama.config` | UHID, hidraw; Wi-Fi country (CFG80211_CERTIFICATION_ONUS, ATH_REG_DYNAMIC_USER_REG_HINTS); nftables FIB for the reverse-path filter |

## Boot chain

```
power on -> XBL -> ABL (abl_a, official 11.0.18MR1_GB, GBL exploit)
  -> efisp: Canoe BDS-esp.efi
     boot root = GPT partition "esp" (FAT32), read from esp only
     canoe.cfg  default linux, silent, Volume Up within 1.2 s opens the menu
       1. Linux   (default)  EFI/BOOT/BOOTAA64.EFI = esp-dispatch
            -> \nx809j\mu\MU.fd at 0xC6900000 -> Mu-Silicium
            -> its boot option: EFI/BOOT/BOOTAA64.EFI again (now under Mu)
            -> EFI/systemd/systemd-bootaa64.efi -> loader/entries/tsurugi.conf
            -> /tsurugi/Image + kaanapali-nubia-nx809j.dtb (+ initrd)
       2. Android            boot_a.efi = the phone's ABL prepared by Canoe,
                             Mode 0 (plain, honest unlocked) -> boot_a
```

Port fixes kept, from `Reixo0/nx809j-mainline` `uefi/`:

- **Orange screen**: `uefi/canoe/skip-orange.py` patches the prepared ABL's
  "unlocked" warning branch. It checks the bytes it replaces; on this phone's
  official ABL it applies (`nx809j-canoe-abl/orange-screen-skip` says
  `applied`).
- **Display power**: `esp-dispatch/dispatch.c` replaces Qualcomm's display
  power protocol before `ExitBootServices`, so the panel stays on into Mu.
- **Large menu font**: `uefi/canoe/canoe-big-console.patch`.
- Not kept: Mode 2 (the Android integrity profile). The Android entry runs in
  Mode 0; `fastbootd-mode2 no`. canoe-image still writes the `.gm2p` sidecar
  (it requires a vbmeta); Mode 0 does not read it.

### Canoe's boot root is the esp partition (Simon's choice A, 2026-11-30)

Upstream Canoe 7.0.11 keeps its files in `persist/efisp.fat`, a FAT image on
the ext4 persist partition, and cannot be told otherwise:

- `SuperFbContainer.c:126` `SfbFindPartitionByName (L"persist", &Parent)` and
  `:156` `Root->Open (Root, &File, L"\\efisp.fat", ...)`
- `SuperFbEntries.c:86`: `canoe.cfg` is read only from that container.
- `LinuxLoader.c:268-283`, `SuperFbEntries.c:1413-1416`: without it BDS opens
  its menu with "Entering Super Fastboot" selected, so Linux cannot be the
  default.
- The efisp partition itself has no room: it is 3.00 MiB (gpt.txt LUN 4) and
  `MU.fd` alone is 3 MiB (`nx809j.toml` `uefi_fd.size = 0x300000`).

`canoe/canoe-esp-boot-root.patch` changes that, in one module:

| File | Change |
| --- | --- |
| `SuperFbContainer.c` | The boot root is the one GPT partition named `esp` with the EFI System type, used through the FAT driver already bound to it. No persist, no ext4, no image map. Two such partitions: refused. |
| `SuperFbFat.c` | The read-only ext4 driver is not started, so persist is never mounted or read. |
| `SuperFbMassStorage.c` | persist is not an export target (menu row and `oem mass-storage` both refuse it). The boot-root export exports esp. |
| `tests/test_container.c`, `tests/Makefile` | The container contract for esp, including "persist: only its GPT record is read". |

Canoe's host test harness runs in the BDS build and passes with the patch.

Behaviour:

- **No `esp` partition, or no FAT on it** (for example before the GPT change):
  the boot root is unavailable. BDS opens its menu with **Entering Super
  Fastboot** highlighted and a 3-second countdown; Super Fastboot works as
  usual. Nothing boots unattended.
- `esp` present but no usable `canoe.cfg`: Canoe probes `boot_a.efi` on it and
  shows the menu.
- Not changed: Canoe also lists systemd-boot's `loader/entries` on its boot
  root as its own "Linux" rows (Canoe boots those kernels itself, on the
  stock UEFI, without Mu-Silicium; untested). Use the **Linux** entry.
  Dropping that scan failed Canoe's own BLS tests (`test_launch.c`
  `TestBootRootBlsEntryIsDiscovered`, `TestBlsDefaultResolution`), so it
  stays as upstream.
- What Canoe itself still writes, as upstream: its boot root (now esp:
  last-boot record, saved defaults), logfs (its debug log), and, when it
  launches the Android entry, the active slot's retry count in the LUN 4 GPT
  attributes of `abl_a` (`SuperFbSlots.c:136` `SfbResetActiveSlotRetry`, from
  `SuperFbLaunchPolicy.c:466`), as the stock ABL's A/B bookkeeping does. It
  reads misc for boot-once records and reboot targets and clears a boot-once
  record it consumes; nothing here writes such a record. Super Fastboot's
  `fastboot flash` can write any partition the operator names; nothing here
  uses it for persist.

### Back to Android

- At power-on: Volume Up within 1.2 s opens Canoe's menu; choose **Android**.
- From Linux: `nx809j-boot-default android-a` makes Android the default
  (`nx809j-boot-default linux` back). It rewrites only `canoe.cfg` on the
  mounted ESP, keeping `canoe.cfg.prev` as Canoe's fallback copy. The system
  adds it with `(nx809jBoot.esp.bootDefault pkgs)`.
- The port's boot-once record (`canoe-once:...` in `misc`) is not used: misc
  is not a partition this work may write.

## Phone inputs

The phone's own files enter the store by hash (`inputs.nix`); they are never
committed or cached. Stage them once on the build host:

```sh
nix run .#nx809j-stage-inputs -- ~/nx809j-edl
```

| Input | sha256 | Used by |
| --- | --- | --- |
| `backup/pass1/uefi_a.img` | `7feb6d76…918e` | Mu-Silicium (the phone's UEFI drivers) |
| `official-abl/abl_B18MR1.img` | `c54776b0…6fb30` | Canoe's Android loader `boot_a.efi` |
| `backup/pass1/vbmeta_a.img` | `41650a27…d85c` | canoe-image (Mode 2 sidecar; unused in Mode 0) |
| `backup/gpt.txt` | `1f5179b4…a5e3` | the GPT check and the real change |

Roots: `${XDG_STATE_HOME:-~/.local/state}/korri/gcroots/nx809j-inputs/`.
Outputs that contain them (`nx809j-mu-silicium`, `nx809j-canoe-abl`, the ESP
image) are `preferLocalBuild` with substitutes off; never push them to a cache.

## Build

```sh
nix build .#nx809j-kernel .#nx809j-efisp .#nx809j-canoe-abl .#nx809j-mu-silicium .#nx809j-esp-dispatch
nix build .#checks.x86_64-linux.nx809j-gpt
nix build .#nx809j-esp-image .#nx809j-rootfs-image   # needs tsurugi-console
```

Measured on aka (2026-11-30):

| Output | Time | Size |
| --- | --- | --- |
| kernel (Image, DTBs, modules) | 62 min wall (aka shared with other builds; an earlier run reached the install step in 27 min) | Image 50 637 312 bytes, DTB 230 592 bytes, modules 105 MiB (1728) |
| `BDS-esp.efi` (incl. Canoe host tests) | 1 min 11 s build phase | 724 992 bytes |
| `efisp.img` | seconds | 3 145 728 bytes |
| `boot_a.efi` (canoe-image, incl. building it) | 54 s | 688 128 bytes |
| Mu-Silicium (`MU.fd` / `Mu-nx809j.img`) | 34 s build phase | 3 145 728 / 100 663 296 bytes |
| `BOOTAA64.EFI` (dispatcher) | seconds | 4 608 bytes |
| `esp.img` + `rootfs.img` (with a minimal stand-in system, not tsurugi-console) | 3 min 50 s | 1 GiB (about 52 MiB used) / 2.0 GiB |

### Mu-Silicium in the Nix sandbox

The port's `uefi/build-mu.sh` runs `mu-silicium-nx809j/build.sh`;
`esp/mu-silicium.nix` follows that script step by step (its `git checkout`
EXIT trap cannot run without `.git`). `stuart_update` would download
Mu-Silicium's external dependencies; in the sandbox they are provided and
marked installed instead: BaseTools' C tools built from `Mu_Basecore`,
nixpkgs' nasm, and the OneCrypto zip by its recorded sha256.

**Pin to confirm.** The port does not record which Project-Silicium/Mu-Silicium
commit it was built against. `esp/mu-silicium-source.nix` uses `4cba43c9`
(2026-10-24), the last upstream commit before mu-silicium-nx809j's last change
(1379a96, 2026-10-27). It builds; whether it boots like the port's own build
is unproven until the phone runs it.

## Partition table

`nx809j-gpt` builds LUN 0's new primary and backup GPT from the phone's
current ones. userdata shrinks to 64 GiB (16 777 216 sectors); after it come
`esp` (1 GiB, EFI System type, 262 144 sectors) and `linux` (the rest, Linux
filesystem type), in the first free entry slots (13, 14). Every other entry
keeps every byte (start, end, type, unique GUID, attributes, name); the
headers keep every field except the CRCs. `verify` refuses anything else.

**Shrinking userdata destroys Android's data**: its filesystem still spans
the old size. Android must format userdata after the change (fastboot `-w`
or recovery). Back it up first.

gpt.txt alone cannot reproduce the table: it has no attribute bits, and no
attribute value reproduces the logged array CRC (011D82FA). The real change
needs the raw sectors. The parent reads them (read only):

```sh
EDL=/nix/store/mgb6l5zwiz910ycgn8k7fbak7bm32ivd-edl-ng-1.5.0/bin/edl-ng
L=~/nx809j-edl/loader/qsahara_device_programmer.xml
# primary: LBA 0-5 (protective MBR, header, entry array, reserved)
$EDL --loader $L --memory Ufs read-sector 0 6 lun0-primary.bin --lun 0
# backup: LBA 248838139-248838143 (last usable + 1 .. backup header)
$EDL --loader $L --memory Ufs read-sector 248838139 5 lun0-backup.bin --lun 0
```

Then, on the build host:

```sh
nix run .#nx809j-gpt -- check --primary lun0-primary.bin --backup lun0-backup.bin --gpt-txt ~/nx809j-edl/backup/gpt.txt
nix run .#nx809j-gpt -- build --primary lun0-primary.bin --backup lun0-backup.bin \
  --gpt-txt ~/nx809j-edl/backup/gpt.txt --out new/
```

`build` refuses unless the raw table matches every field in gpt.txt,
**including both CRCs**, so it can only change the table that was logged. It
writes `new/primary.bin` (LBA 0-5), `new/backup.bin` (LBA 248838139-248838143)
and `new/diff.txt`.

The check (`checks.x86_64-linux.nx809j-gpt`) runs in a VM: a sparse 1 TB LUN
with 4096-byte sectors on a loop device, the synthetic table from gpt.txt, the
change, `sgdisk -v`/`-p`/`-i` and `sfdisk --dump` before and after, a per-entry
diff, and eleven tampered tables plus two wrong inputs, each refused.

## Flashing (parent session only, later)

Not done by anything here. The allowed targets are the new `esp` and `linux`
partitions, `efisp`, and the one LUN 0 GPT change. Order matters: Canoe in
efisp before the esp partition exists only gives Super Fastboot, which is a
safe state; Linux needs all of them.

1. GPT: write `new/primary.bin` at LUN 0 LBA 0 and `new/backup.bin` at LBA
   248838139 (edl-ng `write-sector`), read both back and compare. Then Android
   must format userdata.
2. `esp.img` to `esp`, `rootfs.img` to `linux` (edl-ng `write-part` by name,
   or fastboot from Canoe's Super Fastboot).
3. `efisp.img` to `efisp`: 3 145 728 bytes, sha256 in
   `nx809j-efisp/SHA256SUMS` (`efisp.img` and the unpadded `BDS-esp.efi`); add
   that hash to `edl-write-guarded.sh`'s efisp allowlist, which pads to the
   same size.

Recovery: efisp back to zeros (its stock state, allowlisted) returns the phone
to plain ABL -> Android. abl_a, persist, misc and every firmware partition are
never written.
