# tsurugi console (Nubia RedMagic 11 Pro, NX809J, SM8850 Kaanapali)

> Since 2026-12-16 the device parts of this system (boot, device, audio
> hardware, sensors, haptics, GNSS, video, the NPU, tuning, the USB gadget) come from
> [nixos-nx809j](https://github.com/simonwjackson/nixos-nx809j); the
> tables below describe them as they were ported. What remains here is
> Simon's (../README.md).

> Moved from korri `nix/devices/nx809j` (last there at 03b7365c2) on
> 2026-12-01. The host is now `asama` in mountainous (modules/hosts/asama.nix,
> modules/devices/asama/nx809j.nix, docs/asama.md); "tsurugi" below is its bring-up name.
> Staging paths under `~/.local/state/korri/` on zao still hold the files.

`nixosConfigurations.tsurugi-console`, hostname tsurugi: simon's sway + foot
+ tmux session on the panel, the RNDIS + ACM USB lifeline at `172.16.42.1`
with key-only SSH, NetworkManager Wi-Fi, BlueZ, PipeWire, and the phone's
services ported from the port's `device/rootfs`. It has no Korri product
module. The boot chain (kernel, Mu-Silicium, Canoe, GPT, images) is the boot
worker's: [../README.md](../README.md).

Sources: [Reixo0/nx809j-mainline](https://github.com/Reixo0/nx809j-mainline)
at `6a674f02bc544e5d988c70c6d348151899d85f1b` ("the port"). Every ported file
names its source. Files in `device/` here are byte-identical copies.
Denial assets come from the same pin; see the table below for changes.

| Path (under `lib/nx809j/`) | What |
| --- | --- |
| `default.nix` | The console system, its firmware, the packages, the module check |
| `system/boot.nix`, `system/esp-install.sh` | Kernel, mounts, root growth, the ESP install hook |
| `system/console.nix` | sway + foot + tmux, wvkbd, lisgd, brightness (from tabs6) |
| `system/lifeline.nix`, `system/usb-gadget.sh` | USB lifeline and SSH (from tabs6) |
| `system/network.nix` | NetworkManager, Wi-Fi MAC from persist, resolved |
| `system/device.nix` | rmtfs from copies, tqftpserv, Bluetooth address, modem and ADSP recovery rules, deep idle, zram, GPU |
| `system/audio.nix` | UCM, topology, hexagonrpcd audio PD, PipeWire, per-role volume, firmware |
| `system/audio-policy.*`, `system/audio-usb-names.rules`, `system/denial/audio-never.json` | Which output and input are picked: class rules, USB names, the never-use list (docs/asama.md, "Audio") |
| `system/denial*.nix`, `system/denial/` | Denial session, sysfs access, sleep, sensors, controls, privacy, and stage-2 tuning |
| `system/npu.nix`, `system/npu/fastrpc.nix` | The CDSP (the NPU's processor): Qualcomm's fastrpc, cdsprpcd, the stock FastRPC shells, the test programs (docs/asama.md, "NPU") |
| `audio/` | The AudioReach topology (`scripts/build-topology.sh`) |
| `firmware/` | The phone's own firmware from a local tarball |
| `module-check.nix` | Evaluation assertions (`checks.<system>.nx809j`) |

## Build

On zao, which sends the work to the builders; the phone also builds its
own packages since 2026-12-13 (docs/decisions/asama-heat.md). The
system needs the firmware tarball in the store first (below).

```sh
nix build .#packages.x86_64-linux.nx809j-console-toplevel
nix build .#checks.x86_64-linux.nx809j
nix build .#nx809j-rootfs-image .#nx809j-esp-image   # the boot worker's images of this system
```

## Boot

`system/boot.nix` meets the rules the boot worker's images check:

| Rule | Here |
| --- | --- |
| Kernel | `boot.kernelPackages = pkgs.linuxPackagesFor nx809jBoot.kernel` (`../boot.nix`, the flake's `nx809jBoot`) |
| `/` | `/dev/disk/by-partlabel/linux`, ext4, `autoResize`: `x-systemd.growfs` in the systemd initrd grows it to the partition on first boot |
| initrd | no nixpkgs default storage modules and no TPM2 units: UFS, ext4 and vfat are built into the kernel, which has no `tpm-crb`/`tpm-tis` |
| `/boot` | `/dev/disk/by-partlabel/esp`, vfat, `nofail` |
| Boot loader | `boot.loader.external` with `nx809j-esp-install`; NixOS's systemd-boot installer is off |
| Kernel arguments | the port's Fedora entry (`fedora/rpm/nx809j.conf`) without its bring-up initramfs arguments |

`nx809j-esp-install <toplevel>` (the install hook, run by
`switch-to-configuration boot|switch`) writes only `tsurugi/Image`,
`tsurugi/initrd`, `tsurugi/kaanapali-nubia-nx809j.dtb` and
`loader/entries/tsurugi.conf`, in the layout of the boot worker's
`esp/nx809j-esp-stage.sh`. It never writes `canoe.cfg`, `boot_a.efi*`,
`EFI/BOOT/BOOTAA64.EFI` (the Mu-Silicium dispatcher), `nx809j/mu`,
`EFI/systemd` or `loader/loader.conf`, and refuses an ESP without the
dispatcher and `canoe.cfg`. Each file is written beside its target and
renamed over it.

**One ESP entry, no fallback generation.** This is a deliberate choice for
the first boot (parent decision, 2026-11-30). A switch replaces the only
entry, so a kernel or initrd that does not boot is recovered through Canoe's
menu (Volume Up at power-on, then Android) and a new `esp.img` written from
the build host. Add a second entry and boot assessment before the console
is updated routinely.

### Slot a and the GPT

`nx809j-mark-boot-successful` runs `qbootctl -m a` once per boot, after
`multi-user.target`, as the port's service of the same name does. Without it
ABL counts slot a's tries down on every Linux boot and falls back to slot b.

**This is the only GPT attribute write Linux does.** qbootctl 0.2.2 (the
version the port packages in `fedora/rpm/qbootctl.spec`; nixpkgs builds the
same upstream tag with no patches) sets the "successful" bit, and clears the
"unbootable" bit if it is set, on the entries of the `_a` partitions in the
primary and backup GPT of each LUN that holds them. It never sets the active
slot (`-s`), never names slot b, and is not on `PATH`, so nothing else runs
it by name. `module-check.nix` fails if any other unit calls qbootctl or if
the command line is anything but `qbootctl -m a`.

On a tree without `../boot.nix` the system evaluates with
`pkgs.linuxPackages_latest` as a placeholder (`nx809j.placeholderKernel`);
it never boots the phone.

## Firmware

The phone's firmware is signed for this phone and proprietary. It never goes
into git or a binary cache. The console carries it in its closure
(`hardware.firmware`, uncompressed), so **never push a tsurugi-console
closure or the images made from it to a cache**.

`nx809j-device-firmware` is `preferLocalBuild = true` and
`allowSubstitutes = false`, so Nix never looks for it in a cache, and its
input is a `requireFile` path that exists only in the build host's store.
These attributes do not stop a push: `nix copy` and cache publishing must
leave out the firmware, the console closure and the boot worker's
`nx809j-rootfs-image`, which holds that closure.

| Part | Where it comes from |
| --- | --- |
| Adreno 840 microcode `qcom/gen80200_{sqe,gmu,aqe}` | nixpkgs `linux-firmware` |
| AudioReach topology `qcom/kaanapali/Nubia-NX809J-tplg.bin` | built from `audio/` |
| Everything else (`firmware/default.nix`) | the phone's EDL dumps |

`firmware/default.nix` lays the files out as the port's
`scripts/firmware-files.sh` maps them and squashes `.mdt`/`.bNN` into `.mbn`
as its `scripts/pack-firmware.py` does:

| Output | Source in `~/nx809j-edl/firmware` |
| --- | --- |
| `lib/firmware/qcom/kaanapali/nubia/nx809j/{gen80200_zap,vpu40_2v}.mbn`, `aw9620x_reg_{0,1}.bin` | `vendor/firmware` |
| `lib/firmware/qcom/kaanapali/nubia/nx809j/aw88461_acf.bin` | `vendor/firmware/aw882xx_acf.bin` |
| `lib/firmware/qcom/kaanapali/nubia/nx809j/{adsp,adsp_dtb,cdsp,cdsp_dtb,modem,modem_dtb,ipa_fws}.mbn` | `modem/image/*.mdt` + `.bNN`, squashed |
| `lib/firmware/qcom/kaanapali/nubia/nx809j/modemr.jsn`, `modem_pr/`, `modem_oem/` | `modem/image` |
| `lib/firmware/qcom/kaanapali/nubia/nx809j/{soccp,soccp_dtb}.mbn` | `soccp/image` |
| `lib/firmware/ath12k/PEACH/hw2.0/{amss,m3,aux_ucode,board,regdb}.bin`, `qdss_trace_config.cfg` | `modem/image/peach/{amss20.bin,phy_ucode20.elf,aux_ucode20.elf,bdwlan.elf,regdb.bin,qdss_trace_config_v2.cfg}` |
| `lib/firmware/qca/brhbtfw20.mbn`, `brhbtnv20.*` | `bluetooth/image` |
| `share/qcom/kaanapali/Nubia/NX809J-audio/dsp/adsp/*` | `dsp/adsp` |
| `share/qcom/kaanapali/Nubia/NX809J-npu/dsp/cdsp/*` | `dsp/cdsp` (the CDSP's FastRPC shells, `npu.nix`) |
| `share/qcom/kaanapali/Nubia/NX809J/sensors/{config,sns_reg.conf,registry}` | `vendor/etc/sensors/{config,sns_reg_config}` and `/sensors/registry/registry` from `~/nx809j-edl/backup/pass1/persist.img` (read-only `debugfs`) |

The voice call profile (`voice.bin`) is not included: the port generates it
from the ACDB on a PC (`device/README.md`, "Voice call profile").

### Add the firmware tarball to the store

The derivation's one input is `nx809j-firmware.tar.gz`, pinned by its
SHA-256 in `firmware/default.nix` (`requireFile`). Make it from the EDL dumps
(reads only; the archive is reproducible) and add it to the store as a fixed
output. The archive with the sensors and the CDSP shells has SHA-256
`36bee5596a6ab26f32ef440d47368c982325544d9882314a0bc03ee7a2b1a544`.

```sh
nix run .#nx809j-firmware-tarball -- ~/nx809j-edl/firmware \
  ~/.local/state/korri/nx809j-firmware-cdsp ~/nx809j-edl/backup/pass1/persist.img
nix-store --add-fixed sha256 ~/.local/state/korri/nx809j-firmware-cdsp/nx809j-firmware.tar.gz
nix build .#packages.x86_64-linux.nx809j-firmware
```

To keep the tarball through garbage collection, register a root outside the
checkout:

```sh
p=$(nix-store --add-fixed sha256 ~/.local/state/korri/nx809j-firmware-cdsp/nx809j-firmware.tar.gz)
nix-store --realise --indirect \
  --add-root ~/.local/state/korri/gcroots/nx809j-firmware/nx809j-firmware.tar.gz "$p"
```

If the hash differs, the dumps changed: check them, then update the hash in
`firmware/default.nix`. Never commit or upload the tarball or the build
output.

### How the services find it

The kernel and tqftpserv 1.3 read `/run/current-system/firmware`, the
`firmware_class.path` NixOS sets; tqftpserv serves the modem's `modem_pr` and
`modem_oem` files from next to `modem.mbn` there. hexagonrpcd serves
`share/qcom/kaanapali/Nubia/NX809J-audio` from the firmware's store path
(the port's `/usr/share/qcom/kaanapali/Nubia/NX809J-audio`).

## Orientation

Denial (0.6.12 on, now 0.7.1) consumes `org.steinerd.Sensors1` on the system bus for the
internal DSI panel. `scripts/build-denial.sh` tracks `Reixo0/phonewave`'s
unpinned `main`; the flake locks the observed fork revision `2d77403`.
The daemon and `steinerctl` build natively on aarch64 with the upstream
systemd unit and D-Bus policy.

`nx809j-sensors-hexagonrpcd` uses the same patched hexagonrpc as audio, but
attaches to the sensors PD (`-s`) and serves the private registry. The kernel
creates `/dev/fastrpc-adsp-secure` in the RPMsg probe **after** remoteproc boots
the ADSP and its FastRPC GLINK channel opens. Linux cannot attach the daemon
before remoteproc boot with this interface. Udev requests it at the first
usable device event, and systemd orders it before `steinerd` when both are
queued. This does not restart the ADSP. The initrd derivation does change
because it references the rebuilt firmware tree, not because it runs either
sensor service. If the
ADSP requests the registry too early, resolving that race needs a change at
the kernel/firmware boundary. Check `steinerctl list accel` and
`steinerctl watch orientation` on a cold boot before relying on auto-rotate.
Do not restart the ADSP to recover a failed probe.

## CDSP and FastRPC

Kernel patch 0021 enables the CDSP; remoteproc boots it from
`qcom/kaanapali/nubia/nx809j/cdsp.mbn` and `cdsp_dtb.mbn` when
`qcom_q6v5_pas` loads, as it boots the ADSP. As with the ADSP, the kernel
creates `/dev/fastrpc-cdsp` and `/dev/fastrpc-cdsp-secure` only after the
CDSP is up and its FastRPC GLINK channel opens. `npu.nix` starts
`cdsprpcd` from that device event (udev `SYSTEMD_WANTS`) and binds it to
`dev-fastrpc\x2dcdsp.device`, as upstream's rule does; nothing waits for
it at boot. Only the CDSP's nodes get a rule: hexagonrpcd keeps the ADSP's
node, and upstream's `60-fastrpc.rules` (which would start adsprpcd there)
is not installed.

The user processes run in the stock shells `fastrpc_shell_3` and
`fastrpc_shell_unsigned_3` from the stock dsp partition (`dsp/cdsp` in the
firmware tarball). The package searches `/run/current-system/sw/lib/rfsa/adsp`
and `/run/current-system/sw/lib/dsp` instead of upstream's `/usr/lib/...`;
`npu.nix` links the first to the firmware's `NX809J-npu/dsp/cdsp`.

## Ported, dropped and left out

From the port's `device/rootfs`:

| Ported | As |
| --- | --- |
| `nx809j-rmtfs-copies` (+ service), `rmtfs.service.d/nx809j.conf` | `nx809j-rmtfs-copies`, `rmtfs` (`-s -o /var/lib/rmtfs`, never `-P`) |
| rmtfs 1.3 `rmtfs.rules` | udev package |
| tqftpserv 1.3 (`fedora/rpm/tqftpserv.spec`) | `tqftpserv` |
| `nx809j-bt-addr` (+ service) | `nx809j-bt-addr` |
| `nx809j-wifi-mac` (+ service), `60-nx809j-wifi-mac.conf` | `nx809j-wifi-mac`, `wifi.macAddress = "preserve"` |
| `50-nx809j-usb0-unmanaged.conf` | `networkmanager.unmanaged` |
| `80-nx809j-modem-recovery.rules` | udev rule, byte-identical |
| `80-nx809j-adsp-recovery.rules` | udev rule, byte-identical: an ADSP restart takes storage down |
| UCM `conf.d/kaanapali`, `Qualcomm/kaanapali/Nubia-NX809J` | `ALSA_CONFIG_UCM2` over alsa-ucm-conf |
| `audio/topology/Nubia-NX809J.m4`, `scripts/build-topology.sh` | `audio/topology.nix` |
| `nx809j-audio-hexagonrpcd.service`, `fedora/hexagonrpc` patch at `da7a374` | `nx809j-audio-hexagonrpcd` |
| `modules-load.d/nx809j-audio.conf` | `/etc/modules-load.d`: without it some boots had no sound card |
| `tmpfiles.d/nx809j-cpuidle.conf`, `system-sleep/nx809j-deep-idle` | tmpfiles package, `/etc/systemd/system-sleep` |
| `zram-generator.conf.d/60-nx809j.conf` | `zramSwap` (zstd, 50 %) |
| `nx809j-mark-boot-successful.service`, `fedora/rpm/qbootctl.spec` | `nx809j-mark-boot-successful`: `qbootctl -m a` only (see "Slot a and the GPT") |

| Denial port file | As |
| --- | --- |
| `fedora/denial-nx809j/nx809j-denial.service`, `outputs.conf` | Existing tty1/login session with mobile profile and `--start-locked`. The port's output defaults are only first-use defaults; pass existing writable output state directly to the launcher to keep rotation and refresh intact. |
| `70-nx809j-gpu-floor.rules`, `nx809j-denial.service.d/50-gpu-floor.conf` | GPU minimum frequency permissions for `video`, Denial's 578 MHz interaction floor |
| `80-nx809j-ambient-display.rules`, `etc/denial/ambient-display.json` | Ambient switch permissions for `video`, also set by tmpfiles for the already-loaded panel; Denial's ambient policy, cut to the fields Denial 0.6.12 accepts (`output`, `switch`, `brightness`; 0.7.1 adds an optional `refresh`, not set): it rejects the port's `always_on` and `pulse_ms` (pulse mode, which no released Denial has); `settle_ms` is no longer used (`denial-access.nix`) |
| Wi-Fi `power_save_allowed` (kernel patch 0185) | PCI udev rule sets it to 0 at add/bind and keeps it root's, so Denial cannot allow power save (docs/asama.md, hardware table); NetworkManager's default remains power save off |
| `nx809j-sleep` (+ service), `system-sleep/nx809j-wowlan` | Sleep policy, RTC maintenance and WoWLAN; skip Droidloom wakeup policy and namespace operations when Droidloom is absent. Panel `retain=0` is unchanged. Since 2026-12-17 the post-resume hook is off: nixos-nx809j's `wifi.wakeOnWlan` patches NetworkManager to keep a wake-on-WLAN link on wake (Phonewave's networkmanager-denial) and renew its DHCP lease. |
| `70-nx809j-adsp-wakeup.rules`, `70-nx809j-dma-heap.rules` | Byte-identical udev files for ADSP wake and bounded-access DMA heap |
| `nx809j-sensors-hexagonrpcd.service`, Phonewave `steinerd` | Private sensor registry served at the first ADSP FastRPC device event, plus orientation over QRTR and D-Bus (see “Orientation”). |
| `nx809j-slider`, `nx809j-triggers` (+ units), `70-nx809j-triggers.rules` | Byte-identical scripts/rule, with NixOS evdev Python. User slider follows Denial's graphical session; udev starts the root trigger aggregator. |
| `70-nx809j-leds.rules`, `modules-load.d/nx809j-leds.conf` | `video` write access to LEDs/torch; load pattern trigger in stage 2. Udev helpers use store paths. |
| `wireplumber.conf.d/50-nx809j-roles.conf` | Byte-identical role sinks (the call sink does not supply telephony) |
| `nx809j-privacy`, `nx809j-privacy-system` (+ units, tmpfiles), `nx809j-privacy.lua`, `50-nx809j-privacy.conf` | PipeWire privacy metadata and status plus GeoClue per-app opt-outs. The user script and Lua are byte-identical. The root script bounds and validates the settings files it reads, and leaves GeoClue system components (`system=true`, automatic-timezoned) out of "location in use", as GeoClue's `InUse` does. These switches are not a sandbox. Denial's GeoClue agent serves the users; automatic-timezoned's demo agent serves only its own system user (`denial-privacy.nix`); no external location provider. |
| `90-nx809j-watchdog.conf`, `70-nx809j-hang.conf`, `nx809j-cpufreq-boost.conf`, `nx809j-iris-vaapi.conf` | Byte-identical stage-2 configs; watchdog/lockup diagnostics, prime-core boost and Iris decode-order controls |
| `nx809j-gnss` (+ unit and GeoClue config) | Replaced by Phonewave's dmail (nixos-nx809j `modem.stack = "dmail"`, the default since 2026-12-17): GeoClue reads dmail's NMEA socket, and Droidloom reads `org.dmail.Location1`. `nx809j-gnss` runs only with `modem.stack = "modemmanager"`. |

Integration not ported:

| File or feature | Why / what it needs |
| --- | --- |
| `restart-targets.json`, `nx809j-reboot-linux` (+ service/launcher, polkit 49) | The port writes the first 32 bytes of the **raw `misc` partition** and expects Android to be the default. The restart integration must only write ESP files; no one-shot ESP mechanism was found in the pinned Canoe sources. The existing ESP-only `nx809j-boot-default` changes the persistent default, not the next boot only. Normal reboot stays unchanged. |
| `iio-sensor-proxy.service.d/nx809j.conf`, `hapticd` | Denial uses `steinerd`, not iio-sensor-proxy. Haptics are not verified by the port and are left out. |
| `nx809j-cell-log`, `callaudio.service.d/wait-card.conf`, `/usr/lib/dmail/modem-setup` | dmail runs (nixos-nx809j), without modem-setup: here the modem boots by itself, and a restart resets the SoC. Call audio still needs callaudio, the generated ACDB `voice.bin`, and voice UCM/DSP routing. |
| `nx809j-droidloom-uplink` (+ service) | Droidloom itself runs since 2026-12-14 (`droidloom.nix`, upstream's aarch64 packages; docs/asama.md, "Droidloom"). The uplink steers Android's `dlh<uid>` link out the Wi-Fi (or USB) uplink and `dlm<uid>` out the modem, in routing tables 17701/17702, and plugs a link out while its uplink is gone; nx809j-sleep reads its `/run/nx809j-droidloom-links` state. On 2026-12-14 Android had only `dlh1000` (no `dlm` link), so the mobile half had nothing to steer. Next step. |
| `71-nx809j-rt-boost.conf` | `kernel.sched_util_clamp_min_rt_default = 0`, so Android's real-time threads stop holding the cores at their top clock. Changes every real-time thread on the phone, Denial's too: measure before and after. Next step. |
| `nx809j-media-key` | Sends media keys to Android (`cmd media_session dispatch` through `sudo nsenter`) when no host MPRIS player is active; needs a sudo rule and a Denial key binding. Next step. |
| `50-nx809j-bluetooth-music.conf` | WirePlumber `bluetooth.autoswitch-to-headset-profile = false`: Droidloom keeps a microphone stream open, which moves Bluetooth headphones to the call profile. Changes Bluetooth for Linux apps too. Next step. |
| `48-nx809j-phone-settings.rules` | The 48 polkit rule is for setting the clock, locale and hostname, not privacy; no unrelated privilege grant. |
| `nx809j-modem-watch`, `share/denial/dictionaries` | Modem notifications and the optional Spanish dictionary are outside this device-page port. |
| `50-vaapi.conf` | Do not select `LIBVA_DRIVER_NAME=vpu` without packaging the port's `vpu_drv_video.so`. Iris config and heap access are not a complete VA-API userspace. |
| `nx809j-usb-uplink` (+ service) | The existing USB lifeline replaces the port's NBD/telnet bring-up link. |
| `nx809j-good-modules.service`, `nx809j-mark-good`, `nx809j-keep-pstore`, `systemd-pstore.service.d` | Fedora boot-entry and pstore tooling. |
| `resolved.conf.d/*`, `72-nx809j-linkdown.conf` | Mobile-data DNS and linkdown policy; not needed without Phonewave mobile data. |
| `wireplumber.conf.d/50-nx809j-keep-awake.conf`, `nx809j-power` | Output suspend timing override and battery-drain tool are outside this port. |

## Mesa

The Adreno 840 needs Mesa 26.0 or newer. Korri's nixpkgs has Mesa 26.2.3,
so there is no override; `module-check.nix` fails if it drops below 26.0.
