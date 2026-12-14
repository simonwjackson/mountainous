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

The phone builds its own packages (`max-jobs = "auto"`, two cores a job;
Simon, 2026-12-13), with fuji and yari as its builders. The dock heat test
is still pending (docs/decisions/asama-heat.md). Zao never builds:
evaluate there, copy the derivation to the phone, build it there, switch:

```sh
drv=$(nix eval --raw .#nixosConfigurations.asama.config.system.build.toplevel.drvPath)
NIX_SSHOPTS='-F /dev/null' nix copy --derivation --no-check-sigs --to ssh-ng://root@asama "$drv"
top=$(ssh -F /dev/null root@asama "nix build --no-link --print-out-paths '$drv^*'")
ssh -F /dev/null root@asama "nix-env -p /nix/var/nix/profiles/system --set $top && $top/bin/switch-to-configuration switch"
```

Or build the toplevel from zao, which offloads to fuji and yari, then copy
it and switch:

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

`asama` is enrolled (2026-12-01) and takes `base`, `nx809j`, `kanata`,
`maps`, and Myoko's desktop layers (`desktop`, `desktop-shared`, `files`,
`session-restore`; next section). `phone` and `denial` assume the Korri
product and Denial built from source (x86_64 only); `nx809j` carries
Denial's own aarch64 packages. Plymouth from `desktop-shared` is off until a
cable-in reboot: it changes the initrd.

Denial runs with `DENIAL_NO_VULKAN=1`: Impeller's Vulkan path crashes in
turnip on the Adreno 840.

## Denial's forks

Asama builds Denial from Simon's integration forks (the `fork-integration`
skill); `flake.nix` pins each to the commit of an `integration/*` tag:

| Fork | Upstream | Carries |
|---|---|---|
| `recompithecus/denial` | denialwm/denial | `local/external-only-desktop`, `local/monitor-only-dock`, `local/status-bar` |
| `recompithecus/nutus` | denialwm/denial-apps (Settings) | `local/monitor-only-dock` |

The skill gives a fork a code name so a search for a game does not find
it. Denial is not a game, so its fork keeps the name `denial` (Simon,
2026-12-14; renamed from `abnuo`, branches and tags kept).

## Myoko's desktop

Myoko's Hyprland desktop (Quickshell bars, hypridle and the Platinum lock,
synced notifications, Hensou Files, session restore) is a second session.
Denial stays the default: tty1 logs simon in and the login shell starts
Denial. `lib/nx809j/system/hyprland-session.nix` reads a one-shot request
first and starts Hyprland instead.

| To | Do |
|---|---|
| Hyprland | "Hyprland desktop" in Denial's launcher, or `asama-session hyprland` (as simon or root). Denial closes; Hyprland starts on the next autologin |
| Denial | Super+Shift+E, "Denial" in the launcher, or `asama-session denial`. A Hyprland crash or a reboot also returns to Denial: nothing stores the choice |
| See which runs | `asama-session status` |

Hyprland's lock (hyprlock) asks for simon's fleet password, not Denial's
swipe. The layer's units (Quickshell, notifyd, hypridle, the pairing agent,
Pyxamp, brightness) follow `hyprland-session.target`, not
`graphical-session.target`, which Denial also binds;
`checks.asama-sessions` fails when the layer adds a unit that would start in
Denial. The layer's fixed speaker ranking is off: the phone keeps its media
role loopback as the default. Its theme (Qt platform theme, fonts, Ghostty
config) applies in both sessions, as `desktop-shared` intends for mobile
sessions. Notifications sync as ntfy user `desktop-asama`
(`secrets/notify/asama.yaml`).

The power key: a short press under Hyprland locks (logind's `lock`; the
panel blanks 30 s later); Denial holds logind's power-key inhibitor and
keeps its own handling. A long press still powers off.

Not on the phone in Hyprland: Denial's auto-rotation (steinerd); Hensou
Files and the desktop icons (the Hensou flake publishes x86_64 packages
only, so the `files` layer installs just its polkit rule); Plymouth
(initrd).

## Maps

The `maps` layer (`modules/maps.nix`) brings Pure Maps and OSM Scout Server.
Pure Maps starts in its offline profile: OSM Scout Server serves tiles,
search and Valhalla routes from `~/Maps.OSM` on 127.0.0.1:8553 (a user
socket starts it). Colorado was downloaded on 2026-12-01 (1.3 GB). Add or
update regions in the OSM Scout Server app; leave its "automatic
activation" off, the layer declares the socket. Pure Maps' online and
mixed profiles route with Unzen's Valhalla (router "Unzen (Valhalla)"),
which needs the tailnet. Guidance needs a position from GeoClue: see the
GNSS row below.

## Droidloom

[Droidloom](https://github.com/denialwm/droidloom) runs Android 17 apps as
Denial windows (`lib/nx809j/system/droidloom.nix`, on since 2026-12-14).
It is upstream's NixOS module and package adapted to upstream's aarch64
Pacman packages (runtime and image 0.1.0-66, base 0.1.0-49, gapps
4.9.20260513-49), flake inputs `droidloom-arch-*`, each checked against the
SHA-256 in `lib/nx809j/system/droidloom/release.json` (from the unsigned
`aarch64/droidloom.db`). To update: point the four inputs at a matching set
from the db and copy its hashes to `release.json`.

Google apps (Play Store, Play services) are on
(`mountainous.nx809j.droidloom.gapps`). Android first started with them, so
that storage has them. Turning them off or on later needs the storage moved
away first (`droidloomctl stop`, move
`/var/lib/droidloom/users/1000/data`, switch, `droidloomctl start`): Android
starts again empty.

First setup was the documented helper, as simon (the polkit prompt does
the same):
`sudo /usr/lib/droidloom/droidloom-package-helper setup --uid 1000 --data-home ~/.local/share --state-home ~/.local/state`,
then `droidloomctl start`. It wrote `/etc/droidloom` (GPU: the msm render
node `/dev/dri/renderD128`, native Mesa, no forwarding) and enabled the user
unit, so Android now starts with Denial's session.

| Use | Command (as simon) |
|---|---|
| Start, stop | `droidloomctl start`, `droidloomctl stop` |
| Apps | `droidloomctl applications`, `droidloomctl launch com.android.settings` |
| ADB | `adb -s device:nx809j shell` |

Android takes the phone's identity (`Nubia/droidloom_nx809j/nx809j`), so
upstream's ADB selector `device:droidloom` does not match here; use
`device:nx809j` or `product:droidloom_nx809j`.

Sleep: `nx809j-sleep` acts on Android only while
`/run/droidloom/control.sock` exists (droidloomd runs). Then it forces
Android into deep Doze at the first sleep, lets Android wakelocks and
alarm clocks keep the phone up or wake it, wakes for Android's next wakeup
alarm while Wi-Fi is kept, resets Android's connections before Wi-Fi goes
away, and disables the IPA and alarmtimer wakeup sources while the screen
is off. Without droidloomd, Linux's wakeup sources are left alone.

Not ported yet (lib/nx809j/system/README.md): `nx809j-droidloom-uplink`
(Android has only its Wi-Fi-typed link `dlh1000`; no metered mobile link),
`71-nx809j-rt-boost.conf`, `nx809j-media-key` and
`50-nx809j-bluetooth-music.conf`.

## Tablet monitor

The Galaxy Tab S11 Ultra is a wired monitor for the phone
(`lib/nx809j/system/tablet-monitor.nix`, details and measurements in
`lib/nx809j/system/tablet-monitor/README.md`). Moreland captures a Denial
output, the Adreno converts it to NV12, and the Iris encoder produces
HEVC. ADB carries it to the tablet's hardware decoder. Nothing
runs in software. Plug the tablet into the dock, or into the phone and
run `nx809j-usb-host`. `moreland.service` starts by itself. It
mirrors DSI-1 today; Denial's extended output HEADLESS-1, with touch and
pen bound to it, is `mountainous.nx809j.tabletMonitor.virtualOutput`
(off: it is static and would make the phone act docked without the tablet).

## Hardware status (audit of 2026-12-01)

Checked on the phone; "verified" means seen working on asama, not in the
port's README.

| Part | Status | Evidence, or what it needs |
|---|---|---|
| GPU, speakers, mic, Bluetooth | verified | Simon uses them daily |
| Wi-Fi 5 GHz | verified | HE 80 MHz, 1200 Mbit/s link, -37 dBm |
| Wi-Fi 6 GHz, regulatory domain | verified (US) | Booted 2026-12-01: phy#0 reports `country US: DFS-FCC` (kernel/asama.config options, network.nix sets US, owner decision). Abroad, change the country |
| Wi-Fi power save | off, Denial locked out | broadcast ARP lost in power save (network.nix). Denial sets `power_save_allowed` to 1 whenever every screen is dark; on 2026-12-13 Wi-Fi died twice after an s2idle resume with it at 1 (`qcom-pcie 1c00000.pcie: PM: failed to resume noirq: error -110`, then ath12k `failed to wakeup from wow: -110` and WMI timeouts). A udev rule keeps it 0 and root's (denial-access.nix); deniald then logs `could not change Wi-Fi power save error=Permission denied`. Checked once, 2026-12-13: 5 minutes unplugged with the screen off, 90 s2idle cycles, no resume failure, every ping answered and woke the phone. One run, so the attribute is the likely cause, not a proven one: the 0.6.12 boot that toggled it ran 27 cycles without a failure. A dead ath12k comes back without a reboot: `modprobe -r ath12k_wifi7; echo 1 > /sys/bus/pci/devices/0000:01:00.0/remove; echo 1 > /sys/bus/pci/rescan`; a module reload alone does not |
| s2idle sleep, wake on Wi-Fi | verified | nx809j-sleep slept 28 times in 3 min off the dock; ping and SSH woke it; power key woke the panel at once (retain=0) |
| Sleep failures | fix deployed, sleep test pending | dw9785 (camera OIS, i2c 8-0024) failed suspend with -16 (`cam_cc_cam_top_ahb_clk` stuck off) because WirePlumber's libcamera monitor held its subdev open from boot. That monitor is off (denial-camera.nix) and dw9785 loads again (the cameras need it); a sleep while a camera streams is untested |
| Sleep while docked | blocked on purpose | A forced s2idle on the TB4 dock woke after 4 s, the dock's hub failed (error -108), deniald crashed and the phone reset (2026-12-01). A sleep lock holds while a USB-C partner is attached (denial-sleep.nix) |
| Mobile data IPv6, SMS receive | verified | ModemManager, one SMS listed; sending not tried |
| Mobile data through sleep | fix deployed, sleep test pending | ModemManager no longer crashes at sleep; NetworkManager disconnected the WWAN link at every s2idle entry (26 times in 3 min) and is now patched to leave modems to ModemManager (modem.nix) |
| IPv4 over mobile (464XLAT) | verified | clatd (modem.nix): with Wi-Fi off, ping 8.8.8.8 and an IPv4-only name (github.com) worked |
| Carrier DNS | verified | T-Mobile's resolvers (fd00:976a::9, ::10) answer over UDP and TCP on qmapmux0.0, and resolved's per-link query works. An earlier failure was during the mobile-link churn at every sleep, since fixed. Their DNS64 synthesizes 2607:7700:0:27::/96 (ipv4only.arpa); the well-known 64:ff9b::/96 that clatd uses is routed too |
| GNSS | bridge deployed, fix not yet seen | `nx809j-gnss` receives QMI LOC reports and feeds GeoClue over a local NMEA socket. ModemManager handles mobile data, not GPS; its GPS start still fails with `GeneralError` even with the LOC engine unlocked. |
| Calls | not here | need Phonewave dmail/callaudio and the ACDB voice profile |
| Modem crash recovery | broken (upstream) | restart freezes the SoC; disabled by udev rule |
| Battery, charge limit 70-80 %, thermals | partly verified | battmgr, 276 cycles, 87 % of design capacity. The stored 70-80 % limit was reported but never sent to the charger firmware; device.nix now sends it when the battery appears. Not yet seen holding at 80 % |
| Fan and pump | heat policy running, heat test pending (the phone builds since 2026-12-13) | Booted 2026-12-01: the case zone has its 14 trips and the fan follows it (level 7 at 36-39 °C, about 8200 RPM). The dock heat test (case at or below about 48 °C, battery below 45 °C, few fan changes) is still to run (docs/decisions/asama-heat.md) |
| USB-C host, DP alt mode | verified | TB4 dock: 2880x1800 display, 10 Gbit/s hub, 2.5 GbE. The dock monitor (YMK EM160TP-A) lists 2880x1800 only at 50/100/120 Hz; kernel patch 0013 adds 60 Hz for it, running at 337.8 MHz and 24 bpp with a clean picture (Simon, 2026-12-01) |
| Dock Ethernet firmware | fixed | rtl_nic from linux-firmware (network.nix); re-dock to see r8152 load the patch |
| Touch, volume keys, power key | verified | self-test events |
| Panel after the always-on clock | fix booted, not yet exercised | A wake from the always-on clock left the panel dim, slow and with a tear line until the next full start (Simon, 2026-12-01: gone with the clock off, back with it on). Patch 0014 reinitializes the panel on such a wake (`idle_exit=2`, the default). The first test after boot never entered idle mode (no "blank into idle mode" in the log); look for "wake from idle mode, reinitialized" |
| Game slider | verified | SW_PEN_INSERTED both ways; nx809j-slider turned the flashlight on and off |
| Shoulder triggers | verified | BTN_TL/BTN_TR on the merged gamepad |
| RGB lights | verified (logo, game mode, fan) | white looks yellow/pink: no colour calibration; trigger lights not seen |
| Haptics (AW86938) | verified | hapticd (haptics.nix) finds the motor at boot; Simon felt Denial's feedback on taps and keys |
| Light, proximity, orientation | verified | steinerd: 1-52 lux, Near true/false when covered |
| Iris video decode | verified (V4L2 and VA-API) | H.264 and HEVC 1080p bit-exact with software through V4L2 and through VA-API (video.nix, `vainfo`: H.264, HEVC Main/Main10, VP9 0/2). Firefox 156's own probe (`gfxtest vaapi`) reports VA-API supported; its V4L2 probe also lists AV1, which the VA-API driver does not offer. Playback in a browser on screen not yet seen (headless Firefox never tries hardware decode) |
| Cameras | verified (photos), sleep and video pending | All four sensors probe at boot (kernel patch 0017: the front and aux sensors share cci1 and timed out when probing at once) and stream raw at 30 fps. braun (Phonewave) owns CAMSS and does AE/AWB/focus on the CPU; `braunctl shot` made photos from all four (2026-12-02); Denial's Camera app (upstream denial-apps, GPL) opens them. Apps get the back and front cameras as PipeWire sources from braun-loopback (/dev/video40, /dev/video41, MJPEG, upright portrait); WirePlumber's libcamera monitor is off and CAMSS's raw nodes are hidden. All cameras are untuned (no colour matrix or lens shading) |
| Fingerprint | blocked | KeyMint app is not set up when booting through Mu |
| NFC (ST54L) | untested | driver binds, nfc0; no neard |
| CDSP | missing | no remoteproc node; cdsp.mbn is in the firmware |
| pm8010, pmd802x | broken (upstream) | SPMI transaction failed at probe |
| IR, Hall | not present | no device |
| Headset jack buttons | untested | no headset at hand |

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
