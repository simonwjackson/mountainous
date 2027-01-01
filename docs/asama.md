# Asama

`asama` is Simon's Nubia RedMagic 11 Pro, NX809J: Snapdragon 8 Elite Gen 5
(SM8850, Kaanapali), 24 GB RAM, 1 TB UFS, a 1216×2688 panel. It runs NixOS with
the Denial shell, dual-booted with Android. Brought up 2026-11-30 as `tsurugi`
from korri; moved here 2026-12-01. The config is `modules/hosts/asama.nix`,
`modules/devices/asama/nx809j.nix` and `lib/nx809j/`; the hardware support is the flake
[nixos-nx809j](https://github.com/simonwjackson/nixos-nx809j).

**Never use the fleet installer.** It delegates partitioning to disko, and the
UFS holds modem state, calibration and boot firmware. The installer refuses
`asama` (`checks.install-refuses-asama`). Change the running phone with a
closure copied to it and `switch-to-configuration`.

## Boot

Since 2026-12-17 asama runs [linux-perpetua](https://github.com/denialwm/linux-perpetua),
Denial's phone kernel (nixos-nx809j `docs/perpetua.md`):

ABL (`abl_a`, official 11.0.18MR1_GB, unlocked) → the Canoe boot manager in
`efisp` (BDS patched so its files live on the `esp` partition) → Canoe's
default entry `linux-abl` ("Linux (Perpetua)"): `boot.efi`, a copy of the
phone's ABL that loads `recovery_a` as its boot image → Perpetua's kernel,
which swaps ABL's device tree for its own and mounts `linux` itself → NixOS
stage 2 (no initrd). `recovery_a` holds the current system's boot image;
each `switch-to-configuration` rewrites it (read back and compared).

**Back to the old kernel (Mu):** hold Volume Up at power-on for Canoe's
menu and pick **Linux (Mu)**: Mu-Silicium → systemd-boot → the last system
of the mainline port (Reixo0's nx809j kernel), which the ESP keeps and a GC
root (`nx809j-esp-fallback`) protects. To make Mu the default again:
`nx809j-boot-default linux`. Android is the menu's **Android** entry.
Rolling back to an older Perpetua system: `switch-to-configuration boot` of
that generation rewrites `recovery_a`; there is one Perpetua slot.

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

Never written by any tool: `abl_b`, `xbl*`, `modemst*`, `fsg`,
`fsc`, `fs_bkup`, `ztecfg`, `devinfo`; slot b is never made active.
`persist` is written only under `data/`, by the fingerprint's secure
storage (below).

### The ABL boot (fingerprint)

On 2026-12-17 asama ran `bootChain.via = "abl"` for tests; it is off
again (see "Hard reset at s2idle entry"), but `recovery_a` and the ESP
keep its parts (nixos-nx809j docs/boot-chain.md, "The ABL boot").
Canoe's `linux-abl` entry starts
`boot.efi` on the ESP (Canoe mode 2), a copy of `boot_a.efi` that loads `recovery_a`, which
holds Mu-Silicium without TzDxe; then the dispatcher and systemd-boot as
above. ABL then sets KeyMint up, which the fingerprint needs. The `linux`
(Mu) entry stays in Canoe's menu as **Linux (Mu)**.

With `via = "abl"`:

- Every reboot arms `canoe-once:linux-abl` in `misc`
  (`nx809j-canoe-once.service`); a power on takes `canoe.cfg`'s default
  (`nx809j-boot-default` prints it).
- If an ABL boot fails: hold power to restart; with the default on `linux`
  the phone comes back on Mu. Or Volume Up at power-on, **Linux (Mu)**.
- Android once: `nx809j-reboot-android`.
- `switch-to-configuration` rewrites `recovery_a` when Mu-Silicium changes
  (`nx809j-abl-install`, read back and compared).

Backups taken before the first write (zao, `~/nx809j-edl/before-fingerprint/`,
with `SHA256SUMS`): `recovery_a`, `misc`, `persist`, `efisp`, and the ESP's
files as `esp-files.tar`. The phone also keeps the old `recovery_a` in
`/var/lib/nx809j-abl/recovery_a.before.img`. Undo: nixos-nx809j
docs/boot-chain.md, "Undo" (dd the backup back to `recovery_a` from Linux,
or over EDL).

### Fingerprint

Phonewave's Goodix stack (nixos-nx809j docs/fingerprint.md):
`hardware.nx809j.fingerprint` with the trusted app from the modem
partition's `goodixfp64.*` (`nx809j-goodixfp64.tar.gz`, by hash, made from
`~/nx809j-edl/firmware/modem/image` on zao). Denial's Settings enrols
through `sudo deniald --fingerprint-settings` behind the lock PIN, which
lives in the Goodix PIN provider (`/run/gatekeeper/worker.sock`; simon is
in the `gatekeeper` group). Secure storage writes persist's `data/` and
RPMB counters, which cannot be rolled back (accepted; persist backed up
first).

### Boot screen

Bootvine draws the boot and the shutdown (docs/boot-screen.md), on the plain
kernel console, not in kmscon. It starts in the systemd initrd, about a
second after the kernel, and stays in front on `tty12` until the tty1
autologin is about to start Denial. Then the login stops bootvine and it
switches back to tty1. It shows the tree in TER16x32 (`fbcon=font:`),
76×84 cells in portrait, with the code-page glyph set: square tree lines and
`[ ]` marks. A failed unit stays on screen with its last journal lines. At
power-off it comes back on `tty12` until systemd hands over to
`systemd-shutdown`.

Denial starts from the tty1 autologin at about 11.7 s, before systemd's
startup finishes. Bootvine hands over by itself only to a
`display-manager.service` or at the default target, and the logind session
on tty1 stays inactive while `tty12` is in front. From 2026-12-16 to
2026-12-17 every boot therefore aborted deniald two to five times ("logind
did not activate the session", 5 s each, a core dump each) and reached
`multi-user.target` only at about 39 s: `korri-compositor` waited 30 s for
Denial's socket, and bootvine waited for `multi-user.target`. The login now
runs `mountainous.bootScreen.handOverCommand` just before `denial-session`
(docs/boot-screen.md, "A compositor from a tty login").

An earlier test of a VT switch while Denial runs: a `chvt 12; sleep 2;
chvt 1` on the running phone (2026-12-16) showed that pause and resume:
same deniald PID, "libseat reactivated the KMS session", and the lock
screen drew after the panel woke. Its Flutter engine restarted and logged
six Impeller validation errors, with no visible defect. If Denial stays
black after a boot: `ssh root@asama chvt 1`, or restart `getty@tty1`.

Why not kmscon: the initrd has no msm driver (`DRM_MSM=m`, and the initrd
carries no modules). The only display there is simpledrm on the UEFI
framebuffer, card0 at 1.08 s. msm binds in stage 2, at 6.3 s, and removes
simpledrm; the panel is then card1 (journal of 2026-12-16). kmscon starts on
card0 in the initrd and stays one process through stage 2, so it would lose
its device mid-boot. fbcon moves to msm by itself. Set
`mountainous.bootScreen.kmscon = true` only once msm is in the initrd, or
after a test on the phone shows that kmscon follows the new card.

### AI quota

Since 2026-12-26 the shell has an AI quota tile, and a tap opens its page in
Settings (`plugins/denial_quota`; `mountainous.denialDevice.quotaTile`). The
page needs a shell, a deniald and a Settings that speak the same rows, so
those three come from two scratch branches of their own, both named
`scratch/asama-quota-page`: input `denial-quota-source` (recompithecus/denial:
denial-source plus the fork's quota branches) and `denial-quota-apps`
(recompithecus/nutus: denial-keyring-apps plus the rows). The portal and the
Polkit agent stay on the older pins. Pins and refills also need the quota
router to accept the origin `denial://quota`.

The router's address is `plugins."denial_quota.routerUrl"` in
`~/.config/denial/settings.json`, set by hand on the phone. asama compiles all
three itself: the shell in a minute, Settings and deniald in about ten each.

## Deploy

The phone does not build Nix packages (`max-jobs = 0`). For optional queue work,
see [Builds on asama and daisen](decisions/asama-heat.md). A Nix build
started on the phone goes to the fleet's builders; aka builds ARM, under QEMU
([build-federation](decisions/build-federation.md)). Build the toplevel from
zao, which sends it to aka, then copy it and switch:

```sh
top=$(nix build --no-link --print-out-paths .#nixosConfigurations.asama.config.system.build.toplevel)
NIX_SSHOPTS='-F /dev/null' nix copy --no-check-sigs --to ssh-ng://root@asama "$top"
ssh -F /dev/null root@asama "nix-env -p /nix/var/nix/profiles/system --set $top && $top/bin/switch-to-configuration switch"
```

A switch that must outlive the SSH connection goes through `systemd-run`. Pass
PATH on, or asama's boot hook ends with `ln: command not found`, after the new
system is already the profile:

```sh
ssh -F /dev/null root@asama "nix-env -p /nix/var/nix/profiles/system --set $top && systemd-run --wait --collect --unit system-switch -E PATH=\"\$PATH\" $top/bin/switch-to-configuration switch"
```

Use `boot` and a reboot with the USB cable in when the kernel or initrd
changes. The USB lifeline (RNDIS) answers at 172.16.42.1.

### The switch to Denial 0.7.12, and the way back

Done on 2026-12-27, with one hold of 27 s. Its dmail moved the texts into
`/var/lib/dmail/store`, where the dmail of an older system does not look. **So
never deploy a system with Denial 0.7.10 to asama, and never pick one in the
boot menu, without the way back below:** it would show no texts, and new ones
would go into a second store.

The order was: a snapshot on Aka, `dmail-state hold`, `dmail-state backup`, the
profile, `switch-to-configuration switch` in a unit of its own (`systemd-run
--wait --collect -E PATH="$PATH"`), proof, `dmail-state release`, a restart of
Denial, a snapshot. **From `hold` to `release` the phone can make no call,
emergency calls included**, and has no texts and no mobile data. A restart of
the phone ends the hold.

For the proof read `systemctl show dmail -p ExecStart`, not the unit file: on
asama a drop-in (`dmail.service.d/overrides.conf`) sets the program.

Back to an older system after the release, also from the boot menu, only this
way: `dmail-state hold; dmail-state back /var/lib/dmail-before-back`, then the
old system as the profile and the switch, then `release` with the script from
the folder, as the old system has no `dmail-state`.

### The switch to Denial 0.7.15, and the way back

Installed on asama on 2027-01-01 with `switch`, without a restart of the phone:
the kernel is the same. Denial was then restarted. Two checks cannot run in the
emulated build, so they ran on the phone, and both pass: `vector5-firefox-check`
(Vector5's `passthru.firefoxCheck`; it is not in the system, so copy it over) and
a call to photo search:

```sh
busctl --user call org.denialwm.PhotoSearch1 /org/denialwm/PhotoSearch1 org.denialwm.PhotoSearch1 State
```

On another device, first copy `~/.config/denial` and `~/.local/state/denial`
aside as its user. 0.7.15 rewrites `shortcuts.json` from schema 14 to 15, and
0.7.12 moves a schema 15 file aside and starts with the default shortcuts.
Settings stay at schema 30.

Installed on daisen the same day and in the same way: the kernel and the four
boot images are those of its generation 25, so the boot hook wrote nothing.
`vector5-firefox-check` and `scripts/check-power-limits` pass there.

The way back on asama and on daisen is `/home/simon/denial-before-0715`: `system` names the
system from before, `config` and `state` are the two folders. Make that system
the profile and switch to it, put the two folders back, and restart Denial. Use
the system that is on the device and do not rebuild 0.7.12: upstream's server no
longer has the 0.7.12 packages.

## Private files

The phone's own firmware, its `uefi_a`, ABL, vbmeta and GPT listing enter the
store by hash (`requireFile`) on the build host; nixos-nx809j's `docs/firmware.md` and `docs/install.md` say
how to stage them. They are unfree. The system closure carries the firmware,
so no asama closure and no `nx809j-*` package may go to a binary cache.
Mountainous pushes to none; the nix-extras CI builds only its own list.

## Layers and what is not here yet

`asama` is enrolled (2026-12-01) and takes `base`, `nx809j`, `kanata`,
`maps`, `flatpak`, `ungoogled-chromium`, `onepassword`, `korri`,
`korri-nested` and `artcraft`. `phone` and `denial` assume Denial built from source
(x86_64 only); `nx809j` carries Denial's own aarch64 packages.

## Korri

Korri runs as one window in Simon's Denial session (`modules/devices/korri/korri-nested.nix`,
Korri ADR 0124): `korri-compositor` is Sway as the `korri` account with the
wlroots Wayland backend, a client of `/run/user/1000/wayland-1`. The user
service `korri-parent-wayland-access` follows `denial-session.target` and
gives the group `korri-parent-wayland` traverse on `/run/user/1000` and
read/write on that socket; only `korri-compositor.service` holds the group.
When Denial restarts, the compositor reconnects within 30 s.

Korri's window is full screen (no status bar) because its wlroots asks
Denial for full screen once, when the output window maps
(`WLR_WL_FULLSCREEN=1`, Korri's `wlroots-wayland-fullscreen.patch`).
Denial's switch to the desktop presentation used to drop that request, so
after a mobile → desktop → mobile round trip Korri stayed below the status
bar until its compositor restarted (2026-12-18). denial's
`local/phone-fullscreen-survives-desktop` keeps the request.

Korri is a guest here (`modules/hosts/asama.nix`): the host keeps its own
boot and session. No Korri splash, stock systemd in stage 1 and stage 2,
dbus-broker, tty1 autologin for simon, the USB lifeline instead of Korri's
gadget. Denial keeps the power key, display idle and GPU policy; Korri's
clock governor is off. Without Korri's systemd patch, stopping a frozen
game can fail. Not yet: the switch to Korri's window when a controller
connects (it needs a Denial control command), and InputPlumber's virtual
keyboard and mouse still reach Denial.

Controllers and Denial's dark screen (checked 2026-12-16, Korri main
238fd42). Denial only reads gamepad nodes: no `EVIOCGRAB`, no ACL or mode
change; logind's `TakeDevice` opens them read-write for it. It reads Korri's
seats (Korri Seat P1–P4, `root:korri` 0660) and the RedMagic shoulder
triggers. InputPlumber grabs the Kishi, and korri-inputd grabs InputPlumber's
"Microsoft X-Box 360 pad", so Denial reads nothing from either. The seats
emit only while a game runs. They forward `BTN_MODE` (bit 0x0400 is in
`SUPPORTED_BUTTON_MASK`), but Korri's InputPlumber profile
(`korri-60-xbox_one_gamepad.yaml`) sends the Kishi's home button to D-Bus
alone (`ui_guide`, Korri's system panel), never to the virtual pad. So the
Kishi's home button never reaches Denial, and with Controller wakes the
screen at Home button (the default) no controller wakes asama's dark
screen. A remote client that sends Guide reaches a seat as `BTN_MODE` and
does wake it. Any button wakes it through the seats during a game and
through the shoulder triggers at any time.

Denial runs with `DENIAL_NO_VULKAN=1`: Impeller's Vulkan path crashes in
turnip on the Adreno 840.

## Denial's forks

Asama builds Denial from Simon's integration forks (the `fork-integration`
skill); `flake.nix` pins each to the commit of an `integration/*` tag:

| Fork | Upstream | Carried on 0.7.10 |
|---|---|---|
| `recompithecus/denial` | denialwm/denial | `local/app-menu-stores`, `local/auto-private-check`, `local/data-usage`, `local/design-language-surfaces`, `local/design-language-theme`, `local/drawer-search`, `local/drawer-thumb`, `local/extra-dim`, `local/file-chooser-provider`, `local/home-holds-placed-only`, `local/keyring-after-pin`, `local/landscape-strip-halves`, `local/lock-notes-scroll`, `local/lock-portrait`, `local/osk-app-size`, `local/osk-dictation`, `local/osk-refined-look`, `local/osk-terminal-keys`, `local/overlay-own-entrance`, `local/photo-search`, `local/recents-load-strip`, `local/recents-stats-action`, `local/screen-record`, `local/screenshot-preview`, `local/settings-lock`, `local/shade-clock-room`, `local/speech-contract`, `local/split-cluster-gap`, `local/theme-files`, `local/theme-files-data-usage`, `local/theme-layer`, `local/ui-sheet`, `local/x11-window-hints` |
| `recompithecus/nutus` | denialwm/denial-apps (Settings and the apps) | `local/ai-settings`, `local/auto-private-check`, `local/clip`, `local/clip-live-look`, `local/data-usage`, `local/extra-dim`, `local/file-chooser`, `local/file-picker-choice`, `local/keyring-prompt`, `local/look-theme-layer`, `local/markup`, `local/markup-auto-redact`, `local/markup-kit-host`, `local/ocr-providers`, `local/photo-search`, `local/process-data`, `local/recents-stats-action`, `local/settings-design-language`, `local/settings-dictation`, `local/settings-slider-scroll`, `local/system-plugins`, `local/task-manager`, `local/theme-files`, `local/theme-files-picture-mark`, `local/theming-guide`, `local/ui-sheet` |
| `recompithecus/fenestra` | denialwm/gpui (every GPUI app but Camera) | `local/touch-selection`, `local/press-serial`, `local/late-seat-state`; Markup and Clip also `local/touch-turn` (holds `local/touch-pinch`'s commit) |

The table is of 0.7.10. What a fork carries now, its integration tag's
`.github/README.md` lists, and that is the place to look.

The configuration is v0.7.15 since 2027-01-01 (1d77c018): the three
`denial-arch-*` inputs are its signed packages (Flutter 3.50.3, engine ABI
`denial-flutter-engine-abi=3.50.3.denial1`, Dart 3.14.3, as before), and the
source pins are denial integration/2027-01-01-781312c1cee4 (48 branches),
nutus integration/2027-01-01-cff2b2cb7381 (46 branches on denial-apps 862ba2c)
and phonewave integration/2026-12-26-dde88ac9fba6 (13 branches), one of each
for all apps and all devices. GPUI's locked commit is cf418255; for the apps'
own see "Copying with a finger" below.
rokko builds from the same pins: the package checks that the engine and
the source belong together, and upstream's server keeps only its last
releases.

The move to upstream's dev (2026-12-20). Upstream's 86 commits after
v0.7.5 (15b033b1, #481) do the job of seven fork branches; five more are
rewritten as the part upstream does not do. The last commits of the
retired and rewritten branches stay in integration/2026-12-20-5008926b3588
(denial) and integration/2026-12-20-210f1d8e4923 (nutus).

| Branch (old head) | Upstream | What the fork keeps |
|---|---|---|
| `local/phone-fullscreen-survives-desktop` (1acf3c9b) | f89147db (#463) | Nothing: retired |
| `local/virtual-pointer` (fedf949b) | fd8b7f68, afb6aa75 (#466), only with `automation.protocols` on | Retired; asama's settings-defaults.json sets `automation.protocols`, so wlrctl, wtype and Opensky keep working |
| `local/status-indicators` (1c4fc793) | 6e786221 (#474), `ShellStatusMark` | Retired; Silent mode uses `ShellStatusMark` (denial-plugins 5a67f889) |
| `local/file-chooser` (01080d5a) | 3434e0f3 (#471) and denial-apps 99c7945 | Retired; the fork's dialog is nutus `local/file-chooser` on upstream's request |
| `local/orientation-before-wake` (3babf71e) | 578bbea6 (#473) | Retired; steinerd's fresh reading on a claim (phonewave 6c3c29d) is a patch in nixos-nx809j until its phonewave pin has it |
| nutus `local/app-info-page`, `local/droidloom-unit-path` | denial-apps 8077188, 4ceb423 (#10) | Nothing: retired |
| `local/gamepad-idle` (5352d841) | d1be6de9 (#464): only home lights a dark screen | `power.gamepadWakesDisplay` (home, never, any) |
| `local/x11-window-hints` (abdd69b7) | 34c5e17f (#467): no frame for a frameless-asking window with alpha | Dock, desktop and splash windows frameless; ICCCM No Input windows never focused |
| `local/home-holds-placed-only` (633a668a) | 8692ceb1 (#472), f87799a6 (#452): `offHome`, `newAppsOnHome` | Reads the fork's `seen` and `addNewApps` as `offHome` and `newAppsOnHome`, so a home its user emptied stays empty; saves land whole |
| `local/app-long-press-menu` (ffd546c5) | fd4a01bb, f87799a6, ecfe868c (#452): the hold menu with shortcuts, App info, Remove from home or folder | Hide app, Uninstall on a second tap, the Undo bar (Undo puts an app back in every orientation), the desk launcher's right-click menu. Upstream's drawer hold carries an app onto home, so Hide app is in home's hold menu |
| `local/app-menu-stores`, `local/drawer-search` | none | Ported onto upstream's menu and drawer |

`local/phone-split-strip-halves` is new: it holds `local/phone-split-shell`
and `local/landscape-strip-halves` and passes layout C's taller keyboard
to the split pair, which neither branch knows alone.

### Search in the app drawer

Swipe up on home for the drawer. The keyboard stays down until you tap the
search field at the top. Typing narrows the apps by name, generic name
("browser") and keywords, best match first; Enter opens the first. Back
closes the keyboard, then empties the search, then closes the drawer.
The matching is the desk launcher's (`local/drawer-search`).

### Split screen on the phone

Open two apps. In Recents, tap the icon above one card, choose **Split
screen**, then tap the other card. The first app goes at the top or left.
Use two separate client windows, not dialogs or apps inside the shell.

Drag the divider to resize. Double-tap it to swap sides. Drag to the edge
to expand the other app and keep the smaller one in Recents. Swiping the
pair's card away in Recents asks **both** apps to close.

The phone remembers one pair in the running shell. Turn the phone to move
from rows to columns at the nearest divider stop. Desktop view and external
desks keep their own window placement, tiling and snapping. Return to the
phone to resume the pair. Closing either window ends the pair.

The phone keeps full-screen requests but does not apply them inside a pair.
The lock screen keeps control of input. With the keyboard open, the divider
stays put. For a lower editor in portrait, the pair moves up by at most 70%
of the top pane. In landscape it stays in place. Each app gets its own
keyboard overlap. `osk.resizeApps` uses that overlap for the focused app.

### Sheet keyboard

The sheet keyboard's refined look is back on upstream's split board
(2026-12-19): denial's `local/osk-refined-look` (1ee29936, c546f5ae,
a311d6ec) gives the sheet two tiers of fill and no outlines, lower-case
function labels, outline icons drawn in code, the accent only on Shift's
filled arrow, the layout's name on the space bar, a balloon joined to the
key (80 ms in, 60 ms out) and a line only between two suggestions. Only
letters tick under a swiping finger, and a long press plays the heavy
click. The cluster preset, the per-half space bars and the old plan stay
retired; the deck keeps upstream's look.

The screen comes on upright (2026-12-19): denial's `local/lock-portrait`
is an opt-in setting to always show the lock screen in portrait, as
Android does (`lockScreen.portrait`, off by default on every profile,
settings document only; asama sets it neither in its system defaults nor
in Simon's file, so its lock screen turns with the phone), and
`local/orientation-before-wake` keeps a waking panel dark until the
orientation sensor has read once, then lights it in that rotation
without the turn; a locked wake waits too, since the portrait lock
screen is off. steinerd's first accelerometer vector came 15 to 51 ms
after a cold claim on asama (20 claims); the wake waits at most 100 ms
for it, and steinerd has 450 ms to agree with the edge read from it.

The app menu (2026-12-18): denial's `local/app-long-press-menu` gives
apps on home Android's long-press menu, and the desk launcher the same
menu on a right click. It uses only what Denial and the phone already
have:

| Option | Shown for | Done with |
|---|---|---|
| The app's shortcuts | Apps whose desktop entry lists `[Desktop Action]` groups (Firefox, Chromium, Ghostty) | `AppLauncher.launchAction`: the group's `Exec`, field codes as the main `Exec` |
| App info | Every app | `denial-settings --page=apps`; an Android app opens its own screen, `--page=android-app:<package>` (nutus `local/app-info-page`) |
| Remove from folder | Apps in a folder | `HomeGridController.moveOutOfFolder` (`layout.json`) |
| Hide from home | Apps with a desktop entry | A copy of the entry in `~/.local/share/applications` with `NoDisplay=true` and `X-Denial-Hidden=true`; the user's folder comes first, so the copy wins. Droidloom's entries already live there and are changed in place. Undo (4 s) deletes the copy or writes back the old text. To show an app again later, delete that file |
| Uninstall | Flatpak apps (`X-Flatpak`) and Droidloom apps (`X-Droidloom-Package`), two taps | `flatpak uninstall --noninteractive` (`--system` or `--user`), or droidloomd's control socket, `application_action` `uninstall`. Nix apps have no Uninstall |

The hold stays 380 ms; past 24 lp the menu hands the icon to the drag.
The numbers the shell theme has no token for (row 72 lp, label 20 lp,
dim 28 %, slop, the armed red) are in
`plugins/denial_desktop/lib/src/launcher/app_menu_style.dart`. Droidloom
may write its exported entries again when Android's apps change, which
would show a hidden Android app again.

Screen recording and Clip (2026-12-17): denial's `local/screen-record`
records the screen from the shade's Record screen tile or Power plus
Volume Up, shows a red pill in the status strip, and ends with the
preview card (Edit, Share, Delete); denial's `docs/SCREEN_CAPTURE.md` has
the contract. It needs three programs on deniald's PATH, all in
`environment.systemPackages` (`modules/devices/denial/_session/denial.nix`):

| Program | From | For |
|---|---|---|
| `screen-record` | Phonewave `services/screen/screen-record` at the commit nixos-nx809j pins (`modules/devices/denial/_session/denial/screen-record.nix`) | The capture: without it the shell has no tile and the chord does nothing. It opens `/dev/dri/renderD128` (simon is in `render`) |
| `ffmpeg` | nixpkgs' `ffmpeg` | The recorder's encoder (libx264, AAC, `-movflags +hybrid_fragmented`), the sound (`-f pulse -i @DEFAULT_MONITOR@`, pipewire-pulse's socket `$XDG_RUNTIME_DIR/pulse/native`, which the phone already had: `services.pipewire.pulse.enable`), and the card's first frame |
| `denial-clip` | nutus `local/clip`, its own `apps/clip/package.nix` (`modules/devices/denial/_session/denial/clip.nix`) | Edit and Share on the card; the launcher lists it for `video/mp4` |

One ffmpeg serves all three: `ffmpeg-headless`, the Clip package's
default, has no pulse, so Clip would play without sound.
`checks.asama-denial-clip` keeps the three installed on that one ffmpeg
and runs the ffmpeg for its encoders, the
pulse device and `hybrid_fragmented`. Clip opens from the launcher after
a switch; the tile, the chord, the pill and the card need the new
deniald and shell, so a Denial restart. The hub first left
`local/screen-record` out: it and `local/gamepad-idle` both add tests at
the end of `compositor/system-controls/src/idle_policy/tests.rs`. The
branch now merges `local/gamepad-idle` (8dfd4fd4 since 0.7.5, both kept), so it
carries that branch's commit; a rewrite of `local/gamepad-idle` needs the
merge again, or a `meta/rerere` entry in its place. Not measured on the
phone: the cost of x264 at 1216x2688 and 60 frames a second.

The move to 0.7.5 (2026-12-19). Upstream shipped four of the fork's
changes in its own form, so four denial branches and three nutus branches
are retired (their last commits stay in integration/2026-12-18-0d989ce54078
and nutus integration/2026-12-18-534c539d3973):

| Retired branch (last commit) | Upstream 0.7.5 | What Simon loses |
|---|---|---|
| `local/split-keyboard` (denial 58cbdb44; nutus 9ef80ea) | bc740df5 (#441): from 720 lp wide the sheet splits, each half 32 lp in from the edges, keys at 1.4 times the row height (40 to 60 lp); between the halves the shortcut keys (Esc, Tab, Delete; Ctrl, Up, Alt; Left, Down, Right) under the suggestions, and a number pad where the middle has room. No setting | The cluster preset (`osk.clusterPreset`: D-pad, Number pad or Editing; Settings, Language and keyboard, Keys between the halves) and its switch key, the 36 lp bottom-row floor, the refined look (two tiers, no outlines, accent only on Shift, balloon popup, the layout's name on the space bar), and a space bar per half (upstream: Super on the left piece) |
| `local/settings-defaults` (denial 71b3155b; nutus db813c9) | 24a6fb74, 2fb974e1 (#443): the same `$XDG_CONFIG_DIRS/denial/settings.json`, same schema; the user's file holds only what differs from the shell's, Denial's and the system's defaults; the effective document is published in `$XDG_RUNTIME_DIR/denial/settings.json`, which denial-look reads (denial-apps 40f7569) | Nothing. `scripts/denial-settings-capture` now finds upstream's layer by its own log string |
| `local/window-info` (denial 42a112d1) | d501d4ad (#449): `windows.get` and `denialctl windows`, with `active` per inhibitor and `sleep_holds` (sound, recording, D-Bus) | The portal inhibitor's process (upstream names none), so Tasks no longer ties a D-Bus inhibitor to an app; and the branch's splits of `output_control.rs`, `denialctl.rs` and `frame_timeline.rs`. nutus `local/process-data` reads upstream's report (dff8855) and Tasks says Awake, "Keeps the phone awake", for sound (08ddab1) |
| `local/auto-idle-inhibit` (denial 4ce584a7; nutus 4d5a408) | 1feb20e5 (#446): sound that plays or records holds sleep, not the screen; full-screen motion holds the screen. No setting | The two Settings switches (`power.inhibitWhileMediaPlays`, `power.inhibitWhileFullscreen`; neither was on) and MPRIS as the media signal |

- `local/extra-dim` is kept on upstream's display dialog (a439b1bf,
  04861142: a long press on the brightness bar opens Brightness, Color,
  Extra dim and Automatic brightness). The slider now reads and sets
  upstream's `displaySoftwareDimmingProvider` (the branch's copy is gone),
  so the slider and the dialog's Extra dim bar show one level, with the
  same 25% floor. The long press works on the extended slider too.
  deniald still reports control-socket levels to the shell and lifts the
  dimming in bright light. Upstream's CTM fallback (04ecc66d) dims CRTCs
  without a gamma LUT; asama's CRTCs have one since Perpetua.
- `local/gamepad-idle` (5352d841) and `local/screen-record` (8dfd4fd4, on
  the rebased `local/screenshot-preview` 01728344, merging
  `local/gamepad-idle` again) keep their changes: both add tests at the
  end of `idle_policy/tests.rs` after upstream's own.
- `local/settings-lock` (6bec5e25) names nutus 2e652313; denial's `locks`
  check passes with it.
- The virtual-output patches (`modules/devices/denial/_session/denial/patches`) are
  rebased: 0004's `outputs.virtual.lease` lives in upstream's whole
  `output_control.rs`, beside upstream's `windows.get`.

Checked 2026-12-19 on the combined tree: upstream's compositor package
(`cargo test --workspace --features denial/flutter`, x86_64, on aka)
passed, with and without patches 0002 to 0005; `flutter analyze` with
the 0.7.5 plugin kit found no issue in `denial_flutter_sdk` and
`denial_desktop`, and in `dart_shell` only upstream's own
(`session_power_test.dart`, `requestRestart`). Flutter widget tests were
not run (no `flutter_tester` in the kit). nutus: `cargo test -p
denial-procs -p tasks` passed on aka.

The move to 0.7.4 (2026-12-17). The hub's first rebuild on d9b16ff7 left
seven denial branches out with conflicts; each now sits on d9b16ff7:

- `local/rotation-direct-scanout` is retired: upstream c1074e60 (#438) is
  the same `GlTarget::frame_texture` change, and 3cf11301 also switches a
  rotation at once while the outputs are off.
- `local/gamepad-idle` shrank to one commit: upstream 570ff412 (#437)
  watches the gamepads' evdev nodes as the branch did, so the branch keeps
  only `power.gamepadWakesDisplay` on top of upstream's watcher
  (`input_hotplug/gamepad.rs`), 277 lines in place of 598.
- Upstream now builds each shell settings section's patch from its
  `toJson()` (c0c10444), so `local/extra-dim` and `local/monitor-only` add
  their keys there, and #439 (`osk.resizeApps` never saved) is fixed
  upstream; fork commit 97273363 is gone.
- `local/settings-defaults` keeps upstream's #428 fix (62beccc8): an
  outside edit's bytes become the writer's expectation, and with defaults
  those are the user's file's bytes, so later writes go through.
- `local/split-keyboard` merges v0.7.4 (merge 4c5513ee): upstream's per-key
  pressed notifiers and value-equal key specs (a33f6c47) are ported into
  the branch's split OSK files.
- `local/window-info` reads the game's floors from upstream's sorted
  `Vec<Clamp>` and its timer loop's new `step()`.
- `local/settings-lock` is one commit.

Checked 2026-12-17 on the combined tree: upstream's compositor package
(`cargo test --workspace --features denial/flutter`, x86_64, on aka) passed
1,239 tests, 0 failed; `flutter analyze` with the 0.7.4 plugin kit found
no issue in `denial_flutter_sdk` and `denial_desktop` and one in
`dart_shell`, which plain v0.7.4 has too
(`test/state/session_power_test.dart`, `requestRestart`). Flutter widget
tests were not run: no 3.50.3 `flutter_tester` without an engine build.

Two-finger pan and pinch in Markup (2026-12-17). The GPUI Denial pins
recognises one touch at a time, and while a finger draws it drops every
other touch. `recompithecus/fenestra`, the integration fork of
denialwm/gpui, carries `local/touch-pinch` (commit f9bcf033 on f81e0d23):
a second finger makes the first touch a two-finger gesture, whose
midpoint pans (scroll events) and whose spread pinches (`PinchEvent`s);
a claimed touch drag younger than the slop or 100 ms is cancelled when
the second finger lands, so Markup takes back the stroke it began. Until
0.7.12 only Markup, Clip and photo search were built with it.
nutus's `local/markup` (8bc8597, 007d04c) makes the view follow the
fingers past the canvas's hold, even at the fit, and settle when they
lift, and shows the zoom chip only for a zoom.
Since GPUI 55932858 (Denial 0.7.12) upstream has the pinch itself. The fork
adds only that two fingers also turn (`local/touch-turn`), and all apps build
with it.

Copying with a finger (2026-12-23). GPUI made three mistakes about input
on Wayland. A copy names the press that asked for it, and a finger did
not count as a press. A copy also asked that the pointer or the keyboard
is on the window, and gave up without a word. And modifiers that came
before a keymap ended the app. The fork's `local/touch-selection` and
`local/late-seat-state` repair these, and `local/press-serial` lets a
finger ask for a popup's grab, the window menu, a move and a resize. How
much of it shows on the phone, read in Denial's source: Denial takes a
copy from the app that has the keyboard, whatever press it names, gives
the keyboard to the window a finger touches, and always sends the keymap
first. So only the first mistake can show there. Whomever had it (its
own repository; it said "Copied" and copied nothing). Settings, Tasks
and Calls did not: upstream's c3cc30a6 counts the finger. Markup and
Clip hide it: their pictures go through `wl-copy`, and text in Markup is
copied by Ctrl+C, a key. They all get the fixes for a compositor that is
stricter than Denial, and for a copy that a finger asks of them later.

The lock's GPUI (55932858) counts the finger but not the rest. So every app
builds with that commit plus the fork's branches: the three above,
`local/touch-turn` and `local/external-texture`, as one integration tag
(flake input `gpui-apps-source`). `gpui-source` stays the commit that Denial's
lock names, and no app is built with it as it is.
`checks.asama-denial-gpui` compares the trees and fails when the pin differs
from it in any file that `modules/devices/denial/_session/denial/gpui.nix`
does not list, so when the lock moves, the pin has to move too. Camera keeps
its own older GPUI: it copies nothing.

What holds Settings and Polkit (2026-12-23). Settings builds from `denial-apps-source` with
`gpui-source` and its fixes, and settings.nix asserts both are the commits that
`denial-source`'s `settings/SOURCE_LOCK.json` names (written by the
denial fork's `local/settings-lock`; today nutus e666213d and gpui
55932858). Settings moves only with that lock: a nutus integration tag,
then a denial integration whose lock names it, then
`denial-source`. Acceptance's theme must build against the new
tag too (acceptance.nix only adds `picture_mark`). `denial-keyring-apps`
names the same nutus tag since 2026-12-24: the keyring work that nutus
`asama/keyring-pin` carried on af8c5d3c is in `local/ai-settings` and
`local/keyring-prompt`, and Data usage in `local/data-usage`. The input
stays because naming it turns on Settings' AI providers and the agent's
keyring prompter (from-inputs.nix).

The theme as a package (2026-12-24). asama's shell, Settings, Polkit agent
and Calls read theme packages, `share/denial/themes/<id>/` in the data
folders. The config installs Acceptance's (acceptance.nix `package`, from
the `acceptance` input); `appearance.theme` picks it. A folder of the same
name in `~/.local/share/denial/themes` hides it, so remove a hand-copied
one. Without the package, or when it is refused, they use the compiled
Acceptance, which inherits Denial's values for the fields it lacks. The
other apps still have only the compiled theme. A new package shows after
Denial and the apps start again: they do not see a profile switch.
`denial-source` and `denial-keyring-apps` run ahead of the tags for
this, until the theme branches are in them.

The lock PIN opens the keyring (2026-12-23, keyring.nix). deniald hands
each PIN that unlocked the session to the PAM service `denial-pin`
(upstream denial 1a4895c0). Its stack is `pam_exec.so expose_authtok
quiet` with the full store path of `true` (pam_exec runs it with no PATH),
A gate before them
(`denial-pin-gate`) lets the hand-off run only once Settings recorded
that the PIN opens the keyring (`~/.local/state/denial/keyring-pin`):
without it the first PIN unlock made a second, empty `login` keyring
beside the account-password one. then `pam_gnome_keyring.so` without `auto_start`. The user unit
`denial-secret-service` starts the Secret Service with the session, so
the hand-off finds the daemon. The module opens only the keyring whose id
is `login`; Settings › Lock screen and security › Keyring moves an
account-password keyring to it with a backup. denial's
`local/keyring-after-pin` is the fallback for a keyring the PIN did not
open (Ask after a restart); it is not a duplicate of upstream's hook.

Vector5 (2026-12-25), Denial's web browser, comes from `denial-apps-source` too
(`modules/devices/denial/_session/denial/vector5.nix`), over the Firefox that
its own `firefox/RELEASE` names. Every Denial device has it in the app list,
and moving `denial-apps-source` moves it. Links still open in Chromium; Vector5's
settings can make it the default. `checks.vector5` starts it and opens a page.

One version for all devices (2026-12-25): asama, daisen and rokko take Denial,
the shell, Settings, the Polkit agent and the shared apps from
`modules/devices/denial/_session/denial/device.nix`. `checks.denial-versions`
fails when one of them differs.

Power on Denial upgrades (2026-12-31):

Both `modules/hosts/asama.nix` and `modules/hosts/daisen.nix` select
`power-limits`. That layer installs Power1 and its recovery service and enables
`localPlugins.power` from `simon-denial-plugins`. Leave the layer on both hosts.
Tab S6 does not use it. Silent mode still uses ASAMA’s fan service and hardware switch.

The five levels need
[stepped plugin tiles](https://github.com/recompithecus/denial/tree/local/quick-tile-range)
from the fork; `ShellQuickTilePanel` is upstream since 0.7.15. Nothing is patched
in here any more. `modules/devices/denial/_session/denial/shell.nix` looks in the
pinned source for what the plugins use (stepped tiles, Detail, Status, Tint, live
settings pages and rows) and stops evaluation with the name of the fork branch
that is missing. Do not take a name off that list to get past it: merge the branch.

- Match the plugin repository’s `tools/denial-sdk` (`sdk_revision`) to the
  `denial-source` commit.
- Run the focused `denial-versions` and `power-limits` checks. On both devices,
  verify the five levels, long press, clock ceilings and Reset. Check that Silent
  remains independent on ASAMA. Never remove the service while
  `/run/power-limits/restore.json` exists. Let recovery finish first.
- `korri-limitsd` also writes `scaling_max_freq`: full speed on every CPU policy,
  every 30 s. Power1 watches those files and lowers them again. A ceiling below
  full speed from another program is never overridden: Apply then releases
  Power1's other ceilings and reports `already capped`.

Tasks (2026-12-17): the task manager proposed upstream in
denialwm/denial-apps#11, `modules/devices/denial/_session/denial/tasks.nix`. It lists
open apps by window, the Android container, services and the system, and
closes them. Window facts (paused, keeps the screen on, the game's CPU
floors, and since 0.7.5 the sleep holds of sound and recording) come
from deniald's `windows.get` (`denialctl windows`, upstream since 0.7.5). Other users' processes go through
`denial-procs-helper` under pkexec and the `org.denialwm.tasks.*` actions.
Tasks finds the setuid pkexec through /run/wrappers/bin first on its
PATH. Tapping the load panel under the recents cards opens Tasks
(denial's local/recents-stats-action; the plugin setting
`denial_desktop.recents_stats_action`, Settings > Display > Recents >
Tapping the load panel: Tasks, another app or nothing); the shell part
needs a Denial restart.
`display.rotationAnimation` left `settings-defaults.json` with the move.

Screenshot preview card and Markup (2026-12-16): after a capture the
shell shows a card with Edit, Share and Delete. Edit and Share run
`denial-markup [--share] --fresh --scale S --from X,Y,W,H PATH` through
`/bin/sh`; without `denial-markup` on deniald's PATH the card offers
Delete only. deniald inherits the tty1 login shell's PATH, which holds
`/run/current-system/sw/bin`, so `modules/devices/denial/_session/denial/markup.nix`
in `environment.systemPackages` is enough; its `.desktop` and icon reach
the launcher through `/run/current-system/sw/share`. The program is
wrapped with wl-clipboard on PATH (Copy pipes the PNG to `wl-copy`).
`checks.asama-denial-markup` keeps these. Markup opens from the launcher
after a switch; the card needs the new deniald, so a Denial restart.

Settings moved from denial-apps 16eadef and gpui 47e020d to 364d2bf and
f81e0d23 on 2026-12-16, with `local/droidloom-unit-path`. Of the 34
upstream commits, these reach Settings: dialogs as sheets on the bottom
edge on a modal island and layer, which take the touches around them
(0c31f53, 752b4ec, 767c7c7); the status bar layout from gpui's system
insets (`under_status_bar`, 7428724) and dark glass under bars (7ccdb11);
islands as lit panes in the dark appearance (6a06da5), 10 between
islands and 12 from the edges (35c6857, 422d1e0); and `island_list`, a
virtual list (a5e084a). The rest change Camera, Messages, Calls,
Sensors, Polkit and Packages, which asama does not build from nutus.
gpui's other three commits copy the unchanged start of a frame,
downsample a blur's backdrop with neighbouring threads, and replay a
nested scroll view as its own segment.

nutus's rebuild on 16eadef left `local/extra-dim` out (a merge conflict in
`apps/settings/src/settings.rs`, whose module list upstream sorted). The
branch now merges 16eadef with `extra_dim` in the sorted list, and
`meta/rerere` holds the resolution (2026-12-16).

Monitor only (Settings, Monitor, Phone screen) is one denial branch,
`local/monitor-only`, since 2026-12-15: deniald's policy and input, the
shell's desktop on a lone monitor, then docs and the setting. It replaced
`local/monitor-only-dock` (the compositor half and every Settings lock
bump) and `local/external-only-desktop` (the shell half); their last
commits, 9491c999 and 96f4457f, stay in integration/2026-12-15-559743c6354d.
The Settings lock moved to its own branch, `local/settings-lock`. nutus's
`local/monitor-only-dock` (the Phone screen option) is now
`local/monitor-only`, the same commits.

The branch makes the setting safe. On 2026-12-15 Phone screen was off, the
dock's DisplayPort link failed to train (`link training of LTTPR(s)
failed`, `DP display prepare failed`), deniald had already turned the
panel off, and it kept committing to DP-1 through 62 DPU timeouts in 23 s
until the phone reset. Now the panel turns off only after the monitor has
shown a frame: a page flip with a hardware scanout time. A monitor whose
flips stall, or complete eight times in a row without that time (as they
did on 2026-12-15), lights the panel again and covers nothing until it is
reconnected. The journal says `the monitor showed its first frame` or `the
monitor is not showing frames`. `phoneScreenWithMonitor` stays `true` in
`settings-defaults.json` until Simon tries it again.

Since 2026-12-16 (integration/2026-12-16-1bff0022c01e, commit 55867686) such a monitor is
also turned off, whatever the setting, so deniald stops committing to a
dead link, and lit again after 3 s, at most twice; after that it stays off
until it is reconnected ("Dock and DisplayPort" below).

Two denial branches follow the Linux window-management standards, so a
frameless X11 helper such as Opensky's bar shows without app rules:

- `local/x11-window-hints`: an X11 window whose Motif hint wants neither
  border nor title bar (`_MOTIF_WM_HINTS` decorations = 0, Electron's
  `frame: false`) gets no frame, as KWin, sway and labwc draw none; a hint
  that drops only the title bar keeps the rest, as before. Steam asks for
  decorations = 0, so it loses Denial's frame too. Desktop, dock and splash windows
  are frameless like popups and notifications. A window in the ICCCM No
  Input model (`WM_HINTS` input false, no `WM_TAKE_FOCUS`) is never
  focused or activated. Window types other than normal already floated,
  and `_NET_WM_STATE_ABOVE` already pinned.
- `local/virtual-pointer`: `zwlr_virtual_pointer_manager_v1` for clients
  on Denial's public socket, as sway, labwc and Hyprland offer, through
  the same input routes as a mouse. Absolute motion spans the named output
  or every output's bounding box, as wlroots does. wlrctl and Opensky's
  Denial driver (`modules/desktop/opensky/opensky.nix`) use it.

Denial's own file picker (2026-12-20, upstream request denialwm/denial#471)
is two branches built like the app chooser:

- `local/file-chooser` (denial): denial-portal serves
  `org.freedesktop.impl.portal.FileChooser` (OpenFile, SaveFile, SaveFiles)
  and lists it in `denial.portal`; `denial-portals.conf` routes it to
  Denial, then GTK.
- `local/file-chooser` (nutus): the Polkit agent's `--file-chooser`, a
  sheet on the phone and a window on the desk.

asama runs both from source: `modules/devices/denial/_session/denial/portal.nix` builds
denial-portal from denial-source and `polkit.nix` the agent from
denial-keyring-apps (a nutus commit of its own, so it moves without
Settings); `package.nix` installs them, with the source's `denial.portal`,
over the Arch copies, and starts the portal with `--dialog` on the agent.
The Arch denial-portal started `/usr/lib/denial-apps/polkit`, which NixOS
does not have. `portals.nix` routes FileChooser to `denial;gtk`, which
`checks.denial-portals` asserts.

Branches that upstream now carries were retired on 2026-12-14; their last
commits stay in the older `integration/*` tags:

| Retired branch | Replaced by upstream |
|---|---|
| `local/screensaver-inhibit` (denial) | 55bdef9d (#412): denial-portal serves `org.freedesktop.ScreenSaver` and the Inhibit portal; a cookie ends when its app leaves the bus |
| `local/hide-gesture-hint` (both) | 0fe05765 (#418) and denial-apps 4a9576d: `appearance.hideGesturePills` (Settings, Display, Gestures, Hide gesture pills) replaces `appearance.gestureHint`; it also hides the lock screen's pill and the open keyboard's pill |
| `local/keyboard-resize` (both) | 55655d56, f3ab73f4, dffe7723 (#420) and denial-apps 4a9576d: the same `osk.resizeApps`, one resize per show and hide, full-screen apps left alone (Settings, Language and keyboard, Resize apps above the keyboard) |
| `local/immersive-gesture-bar` (denial; last commit 3b75c359) | Retired 2026-12-14; upstream 6d5d8319 (#419) as is. Dropped: Back off while tucked, 2.25 s reveal (upstream: Back works over tucked pills, reveal 3 s) |
| `local/status-bar` (denial; last commit 71752fe8) | 1fe52b50 (#409, v0.7.3) as is: every item of the status row on one centre line, marks 13 tall, 8 between groups and 3.5 between a label and its mark, and new signal, Wi-Fi and battery marks. Dropped: the branch's sizes (marks 14 tall, 4 between a label and its mark) |
| `local/rotation-animation` (denial, last commit bf82128a; nutus, last commit 18b546fa) | 11ef3eef and 6badf091 (#421, v0.7.3): Android's turn and fade (283 ms, 383 ms for a half turn) is the only rotation, with no setting. Dropped: the `display.rotationAnimation` key and its Settings choice (Display, Screen rotation, Animation), the `turn` choice (upstream's old stretching turn) and the `fade` choice (120 ms out, then 200 ms in) |
| `local/rotation-direct-scanout` (denial; last commit 1ea041fb, in integration/2026-12-17-99e66cdac35a) | Retired 2026-12-17; upstream c1074e60 (#438, v0.7.4) is the same change: `GlTarget::frame_texture`, the scanout texture when Flutter draws straight into scanout, at both copies of the turn. 3cf11301 (#438) also switches a rotation at once while the outputs are off |
| `local/split-keyboard`, `local/settings-defaults`, `local/window-info`, `local/auto-idle-inhibit` (denial; the first three also nutus) | Retired 2026-12-19 for upstream #441, #443, #449 and #446 (v0.7.5); see "The move to 0.7.5" |
| `local/gamepad-idle`'s evdev watcher (denial commit 1f0b58f6; the branch's last full commit caf4a8ad, in integration/2026-12-17-99e66cdac35a) | 570ff412 (#437, v0.7.4): deniald watches the gamepads' evdev nodes (udev `ID_INPUT_JOYSTICK` that libinput leaves), read only, with joydev's step per axis. The branch keeps only `power.gamepadWakesDisplay` |

Denial accepts no pull requests, so its fork's branches stay `local/*` and
never become `pr/*`. A change reaches upstream as an issue that links the
branch:

| Branch or problem | Upstream issue |
|---|---|
| `local/status-bar` (retired; upstream 1fe52b50) | denialwm/denial#409 (done in 0.7.3) |
| Wi-Fi power save log spam (`could not change Wi-Fi power save`) | denialwm/denial#410 |
| `local/screensaver-inhibit` (retired; upstream 55bdef9d): `org.freedesktop.ScreenSaver` Inhibit and UnInhibit hold idling off, as a Wayland idle inhibitor does (X11 and SDL games) | denialwm/denial#412 (done in 0.7.2) |
| Split screen (feature request; the fork's work is a mock-up only, no branch yet) | denialwm/denial#411 |
| `local/hide-gesture-hint` (both forks, retired; upstream `appearance.hideGesturePills`): Settings, Display, Navigation, Gesture hint (`appearance.gestureHint`, on by default) hid the home pill and the keyboard's swipe pill; the swipes stayed | denialwm/denial#418 (done in 0.7.2) |
| `local/immersive-gesture-bar` (retired; upstream 6d5d8319 as is): upstream tucks the gesture pills over a full-screen app; the branch added Back off while they are tucked and a 2.25 s reveal | denialwm/denial#419 (done in 0.7.2) |
| `local/keyboard-resize` (both forks, retired; upstream has the same `osk.resizeApps`): Settings, Language and keyboard, Make room for the keyboard made the focused phone app shorter by the keyboard's height while it shows, as Android does | denialwm/denial#420 (done in 0.7.2) |
| `local/rotation-animation` (both forks, retired; upstream 11ef3eef and 6badf091, with no setting): Settings, Display, Screen rotation, Animation (`display.rotationAnimation`): Turn (`turn`, the default, upstream's stretching turn), Turn and fade (`crossfade`, Android's 283 ms rotation) or Fade (`fade`, 120 ms out then 200 ms in); the last two hold the old frame until the windows on screen have redrawn at the new size, at most 2 s. GLES outputs only; a Stagecraft output turns instead | denialwm/denial#421 (done in 0.7.3) |
| `local/gamepad-idle` (both forks): gamepad buttons and stick motion reset the idle clock, as touch does. Upstream's joystick watch opens `/dev/input/js*` through libseat, which logind (`TakeDevice`) and seatd refuse, so it never worked; the branch watches the gamepads' evdev nodes that libinput leaves alone (udev `ID_INPUT_JOYSTICK` without a type libinput keeps), only reads them and never grabs them (logind opens them read-write), with joydev's axis threshold scaled to each axis's range. Gamepad input keeps a lit screen on; a screen that idling or the power button turned off lights only as Settings, Power, Controller wakes the screen says (`power.gamepadWakesDisplay`): Home button (`home`, the default, `BTN_MODE` only), Never or Any button. Other gamepad input on a dark screen changes nothing: no timer resets, so it still locks and sleeps on time. Waking from suspend is the kernel's wakeup sources, not this setting. | comment on denialwm/denial#437 (Zhisr reported the same joystick cause on logind; https://github.com/denialwm/denial/issues/437#issuecomment-7783494941); the watcher is done upstream in 0.7.4 (570ff412). Since 2026-12-17 the branch is `power.gamepadWakesDisplay` alone, on upstream's watcher: ISSUE_WAKE |
| `local/extra-dim` (both forks): Settings, Display, Extra dim on the brightness slider (`appearance.extraDim`, off by default) makes the shade's brightness bar the backlight above 40% and software dimming (100% to 25%) below it, with a stop at the boundary: a 24 px pull with the bar stretching, then a haptic tick; going up passes freely. Notches mark the stop, the icon turns to a moon below it, and Settings shows one Brightness slider ("Extra dim 37%"). deniald lifts the dimming when a dimmed panel turns on in 1,000 lux or more (asama read 93 lux indoors at midday); dimming starts at 100% each session, as before. | denialwm/denial#445 (upstream 0.7.5 shipped extra dim as a bar in a display dialog; the branch keeps the slider on upstream's provider) |
| `local/settings-defaults` (both forks, retired 2026-12-19): deniald layers the user's `settings.json` over `$XDG_CONFIG_DIRS/denial/settings.json` and writes only the values that differ from it; denial-look (the apps' look) reads the two the same way. Asama's use is under "Settings" below. | denialwm/denial#443 (done in 0.7.5: 24a6fb74, 2fb974e1) |
| `local/monitor-only` (both forks): Settings, Monitor, Phone screen (`power.phoneScreenWithMonitor`, on by default). Off, a connected monitor turns the phone's panel off as a closed lid does, once the monitor has shown its first frame; the monitor runs the desktop shell, the panel's touch does nothing and the power button stays the phone's. A monitor that never shows a frame, or stops showing them, leaves the panel on, is turned off and is tried again twice, 3 s apart, then stays off until it is reconnected. | denialwm/denial#444 |
| `local/rotation-direct-scanout` (denial, retired 2026-12-17; upstream c1074e60): upstream's GLES rotation (#421) copied its snapshot and live layers from `render_texture`, which is 0 when Flutter renders straight into the scanout buffers, as on asama (`offscreen_blit=false`). Both layers were black, so the screen went black for the hold and the turn and the new layout showed only as it faded in. The branch copies from the scanout texture there. | denialwm/denial#438 (a follow-up to #421; done in 0.7.4) |
| `local/split-keyboard` (both forks, retired 2026-12-19), phase 1 of 2: the sheet keyboard splits into two halves at the panel's edges when a thumb cannot reach the middle (360 lp) or full-width keys would be flatter than 1.6 to 1 (on asama: landscape, not portrait). A cluster stands between the halves: D-pad, Number pad or Editing (`osk.clusterPreset`; Settings, Language and keyboard, Keys between the halves). Its top-left key switches the preset: tap for the next, hold for the list. Keys with no room go to the strip toggle's shortcut row. Each half has its own space bar; a swipe reaches deniald as on the unsplit board. Each half stands 32 lp in from the screen's edge (`OskSplitRules.edgeInset`; the thumb reach counts from there), so its outer key centres are about 11 mm in; the gap and the cluster give way first, then the inset, then the keys. In asama landscape that leaves the cluster three columns, so some preset keys (D-pad: Page, Super, Language; Number pad: the number pad) move to the shortcut row. The sheet grows until the bottom row is drawn at least 36 lp tall, within 65% of the view (asama landscape: 286 lp with the handle, keys 59 × 36). The sheet also takes the approved refined look (two tiers, no outlines, accent only on Shift, balloon popup, the layout's name on the space bar). Phase 2, resizing the width and height by hand, is not in it. The approved mock-up is `/tmp/split-osk-mock/`. | denialwm/denial#441 (done in 0.7.5: bc740df5, upstream's own design) |
| `local/droidloom-unit-path` (nutus): Settings found Droidloom's user unit only at `/usr/lib/systemd/user/droidloom.service`; NixOS installs it in `/etc/systemd/user`, so Settings said Droidloom was not installed and its switch would link the session to a missing file. The branch looks in `/usr/lib` first (Droidloom's updater expects that link), then in the user manager's other unit folders in systemd's order, and links to the unit it finds. | denialwm/denial-apps#10 |
| `local/auto-idle-inhibit` (both forks, retired 2026-12-19): Settings, Power, Automatic idle actions: Stay awake while media plays (`power.inhibitWhileMediaPlays`) and Stay awake in full screen (`power.inhibitWhileFullscreen`), both off by default. deniald follows MPRIS players on the session bus: while one says Playing, display-off, lock and sleep hold, but a screen already off stays off (a new non-waking `IdleInhibition::Hold`). The focused full-screen window holds them while it shows on a lit screen, not minimized or under the lock screen. | denialwm/denial#446 (done in 0.7.5: 1feb20e5, sound holds sleep and full-screen motion holds the screen, no setting) |
| Shell never saves `osk.resizeApps` (#420): the SDK's OSK settings patch has no case for `resizeApps`, so `osk_settings_test.dart` fails on `main`; the three-line fix was fork commit 97273363 on `local/split-keyboard` | denialwm/denial#439 (done in 0.7.4: c0c10444 diffs each section's `toJson()`; 97273363 dropped) |
| Screenshot preview card (Edit, Share, Delete after a capture, on the phone and the desktop; fork branch `local/screenshot-preview` on denial) and the markup app it opens (nutus `local/markup`); filed by another session | denialwm/denial#442 and denialwm/denial-apps#9 |

The skill gives a fork a code name so a search for a game does not find
it. Denial is not a game, so its fork keeps the name `denial` (Simon,
2026-12-14; renamed from `abnuo`, branches and tags kept).

Each fork has one Settings lock: `local/settings-lock` on
`recompithecus/denial` pins `settings/SOURCE_LOCK.json` and the
`denialApps` input to the current `recompithecus/nutus` integration tag.
A new nutus branch moves that pin there, then both forks are rebuilt, and
`denial-apps-source` follows (settings.nix asserts that they match).

## Settings

Denial's settings are declared in mountainous. The phone's Settings app and
the shell still change them at once, without a deploy.

- `modules/devices/denial/_session/denial/settings-defaults.json` becomes
  `/etc/xdg/denial/settings.json` (`denial-settings.nix`, option
  `mountainous.nx809j.denial.settingsDefaults`; a copy, not a store link,
  so deniald's watch sees a deploy change it).
- deniald (upstream since 0.7.5, #443) layers simon's
  `~/.config/denial/settings.json` over it: objects merge key by key, other
  values replace. It writes that file with only the values that differ from
  the defaults, plus `version` and `revision`. A value set back to its
  default is dropped. A wipe and reinstall starts from the defaults.
- `scripts/denial-settings-capture` reads the phone's file over
  `ssh root@asama` and prints the change it would make to the defaults file
  (a dry run: nothing is written, here or on the phone). `--commit` writes and
  commits it. `--clear-phone` writes the phone's file down to its volatile
  fields, and stops unless the running deniald has the layer, the phone's
  `/etc/xdg/denial/settings.json` equals the repo's file, and every override
  is already in it. `scripts/test-denial-settings-capture.py` tests it.
- Volatile fields are set by the session and never captured: `revision`,
  `rotationLockSupported`, `rotationLock.orientation` (the orientation the
  lock froze), `osk.activePredictionLanguage` (switched from the keyboard)
  and `plugins."denial.airplane_mode"` (airplane mode's state and what it
  restores).

The flow: change settings on the phone; when happy, run the capture with
`--commit`, push and deploy; then run it with `--clear-phone`.

Migration, once: the defaults file is the phone's `settings.json` of
2026-12-14 (revision 45) without the volatile fields. Until it is reduced,
the phone's full file shadows every default, though with the same values.
After the deploy that brings the layer and a restart of Denial, run the
capture (dry run). If it shows changes made since, commit, push, deploy and
run it again. When it shows none, run `--clear-phone`.

Limits: the phone's file cannot remove a key the defaults set, only change
it. An app started before `/etc/xdg/denial/settings.json` existed takes its
look from it at its next start.

## Sounds

Denial 0.7.12 has tones of its own, played by Phonewave's `denial-sounds`
(`denial-sounds.nix`, on every Denial device). Each kind has its own volume,
whatever the media volume is. Settings > Sound changes all of this on the
device; the defaults are in the two `settings-defaults.json`.

| What | Who plays it | Default here |
| --- | --- | --- |
| A call | `calls-manager`, with the tones built in | `sound.ringtone` "none": it only vibrates (Simon, 2026-12-26). "" would ring aloud with Denial's tone |
| An alarm | `denial-clockd` | Denial's tone, never under 15% |
| A notification | deniald | `sound.notificationTone` "none": silent (Simon, 2026-12-26) |
| A text, a chat | Whomever itself; it asks deniald for silence | Whomever's own setting |

A call also vibrates, unless `sound.vibrateForCalls` is false. Do not disturb
silences notifications, and not calls or alarms. The volume keys change the
volume of what rings, 5% a press, and that stays for the next call.

## Settings > Plugins

NixOS chooses asama's plugins; the phone cannot change them. Since Denial
0.7.12 the plugin manager's command is not installed (`package.nix` removes
`bin/denial-plugins`): Settings then has no plugin switches, and lists only
the running plugins that have options of their own. Before, the page read
"Built into this system" (nutus `local/system-plugins`, now upstream's list).

Why the plugin manager cannot work here (checked 2026-12-17): its `add`
first verifies the release build kit, and autoPatchelf rewrote the kit's
programs (font-subset, gen_snapshot, impellerc no longer match kit.json:
"Build kit input changed"). With a clean kit, `apply` would still compile
on the phone outside the queue, and deniald turns away its
compositions (the source marker below). Denial has no runtime switch per
plugin (its PLUGIN_DEVELOPMENT.md rules one out), so turning a built-in
plugin such as the clock off is a change here and a system update.

## Caffeine (a Denial plugin)

Caffeine is a quick-settings tile (coffee cup, "Caffeine", On or Off).
While it is on, the display does not turn off, lock or suspend when idle.
A Denial restart or a shell refresh starts it off. Its page under Settings >
Plugins > Plugin settings has one switch, "turn off with the screen".

- Source: github.com/simonwjackson/denial-plugins `plugins/caffeine` (the
  `simon-denial-plugins` flake input; `from-inputs.nix` takes its
  `lib.localPlugins.caffeine`). It provides `ShellQuickTile` and
  `ShellSettingsPage`, so Plugin Manager could also build it.
- Composition: `shell.nix` takes `localPlugins` and compiles each into
  dart_shell: a path dependency on `plugins/<name>`, its `pubspec.lock`
  entry, and its calls under each `ReferenceDesktop` argument
  (`quickTiles`, `settingsPages`, `surfaces` and the rest of `contracts` in
  `shell.nix`) passed in `lib/main.dart`. The build fails when a plugin's
  `provides` and its calls disagree. Settings > Plugins cannot do this on asama: the shell's
  source marker is the fork's revision, so deniald turns away compositions
  built from the release kit (`package.nix`). A new main.dart shape in a
  Denial bump fails the build at `substituteInPlace`; compose by hand then.
  A local plugin may use only hosted packages that dart_shell's lock holds.
- How it holds the screen on: since 0.7.2 denial-portal owns
  `org.freedesktop.ScreenSaver` on the session bus (upstream 55bdef9d, which
  replaced `local/screensaver-inhibit`); deniald starts the portal with the
  session. On, the tile opens its
  own session-bus connection (pub `dbus`, as the SDK's media and tray
  services do) and calls `Inhibit("Caffeine", "Keep the screen on")`. Off,
  it calls `UnInhibit(cookie)`. When that fails, or the shell goes away, it
  closes the connection, and the portal drops every cookie of a client that
  leaves the bus.
- Tests: `test/` runs against a private D-Bus bus (package:dbus's
  `DBusServer`) with a recording ScreenSaver. They need Flutter 3.47.5 with
  Denial's framework, as on aka in `~/scratch` (`flutter-denial.env`, run
  inside `steam-run`), with a `pubspec_overrides.yaml` for the SDK pair of
  the pinned fork and dart_shell's `pubspec.lock` as the starting lock.

## Tailscale (a Denial plugin)

A quick-settings tile (globe with a lock, "Tailscale"). A tap connects or
disconnects, as `tailscale up` and `tailscale down` do; it reads Connected,
or "via <node>" while an exit node is in use. A long press opens a panel like
Wi-Fi's: None, each peer that offers an exit, and Allow LAN access.

- Source: denial-plugins `plugins/tailscale` (`from-inputs.nix`,
  `tailscale = config.services.tailscale.enable`). It talks to tailscaled's
  local API on `/var/run/tailscale/tailscaled.sock`.
- The panel needs `ShellQuickTileDetail`, the fork's
  `local/quick-tile-detail`, which no Denial release has:
  `denial-source` is the theme pin merged with it
  (`scratch/asama-quick-tile-detail`). A new asama pin needs that branch
  merged in again, or the build fails on the plugin's import.
- tailscaled takes changes only from root or its operator:
  `network.nix` sets `services.tailscale.extraSetFlags = [ "--operator=simon" ]`.
- The tile, the panel and the page follow tailscaled's `watch-ipn-bus`
  stream and read the status only when it announces a change: no polling.
- The panel ends with More settings, which opens the plugin's read-only page
  in Settings (status, exit node, account, tailnet, device name, Tailscale
  IP). That needs `local/live-settings-page` in `denial-source` (the
  page follows Tailscale) and nutus `local/plugin-page-route` in
  `denial-keyring-apps` (`settings plugin:<page id>`), merged on nutus's
  `scratch/asama-plugin-page-route`. Without the route, More settings opens
  Settings and the page is under Plugins.

## One session: Denial

Denial is the phone's only desktop: tty1 logs simon in and the login shell
starts Denial. Myoko's Hyprland desktop ran here as a second session from
2026-12-02 (`0e034fcb`) until Simon removed it on 2026-12-13, with its
layers (`desktop`, `desktop-shared`, `files`, `session-restore`) and so its
Platinum and Memphis themes, which also restyled Qt apps and fonts inside
Denial. `checks.asama-sessions` keeps tty1 autologin and fails if Hyprland
comes back. Left behind on purpose: the ntfy user `desktop-asama` on Rakku
and `secrets/notify/asama.yaml` (unused until a layer reads them again).

## Maps

The `maps` layer (`modules/navigation/maps.nix`) adds Wayfare to the Denial launcher
beside Pure Maps and OSM Scout Server. Since 2026-12-23 Wayfare needs no
network and no fleet server: it starts its own `valhalla_service` with the
roads of its Colorado pack, and searches and draws from the same pack. The
packs are in `~/.local/share/maps/packs/` (Colorado to Cheyenne and Laramie,
1.3 GB) and stay out of Nix; `packs/INSTALL.md` in the Wayfare repository says
how to put one there. The `wayfare` input needs SSH read access to the private
repository. The older single map, `~/.local/share/maps/nocolo.pmtiles`, still
works without a pack.

Pure Maps starts in its offline profile: OSM Scout Server serves tiles,
search and Valhalla routes from `~/Maps.OSM` on 127.0.0.1:8553 (a user
socket starts it). On 2026-12-23 that folder did not exist: home was made
again on 2026-12-13 and the Colorado download of 2026-12-01 went with it, so
Pure Maps has no offline data until a region is added. Add or update regions
in the OSM Scout Server app; leave its "automatic
activation" off, the layer declares the socket. Pure Maps' online and
mixed profiles route with Unzen's Valhalla (router "Unzen (Valhalla)"),
which needs the tailnet. Guidance needs a position from GeoClue: see the
GNSS row below.

## ArtCraft apps

The `artcraft` layer (`modules/desktop/apps/artcraft.nix`, 2026-12-18) keeps ArtCraft
Launcher, PhotoCraft, FigCraft, CADCraft, Craft Anything and ArtCraft
Studio installed as release AppImages in `~/Applications`. Nix declares the
list, never the versions. The `artcraft-apps` user unit (a timer: after boot
and daily) installs a missing app's latest release, checked against the
release's `SHA256SUMS.txt`, and writes its menu entry with the launcher's
`X-ArtCraft-Launcher` mark. The launcher updates the apps in its catalog.
ArtCraft Studio is not in that catalog, and the launcher's flake does not
build (2026-12-18: Cargo rejects its egui patch offline, and its build.rs
fetches the signed catalog), so the unit moves those two to each newer
release itself. It never replaces a file
and never installs an older version. To remove an app for good, take it out
of `mountainous.artcraft.apps` first; the unit puts back what is missing.
`journalctl --user -u artcraft-apps` shows each run.

## Browser

The browser is ungoogled-chromium 153 from nixpkgs (the
`ungoogled-chromium` layer, `modules/desktop/browser/ungoogled-chromium.nix`, since
2026-12-14). Firefox stays. Plain Chromium is gone: nothing else on asama
used it. The layer is for the phone only until Simon approves it; Myoko
keeps the desktop layer's Chromium with CDP.

**Profile.** ungoogled-chromium uses Chromium's directory,
`~/.config/chromium`, so Simon's profile, sign-ins and extensions carry
over; the version is the same (153), so nothing is migrated. Chrome sync and
browser sign-in do not exist in ungoogled; signing in to Google on the web
works. Extensions that came from the Chrome Web Store stay installed but no
longer update by themselves: ungoogled removes the extension update check.
chromium-web-store shows and installs their updates.

**No CDP port.** Nothing on asama passes `--remote-debugging-port`; the
desktop layer that did is not on asama (`checks.ungoogled-chromium`). The
browser's own switches are:

| Switch | Why |
|---|---|
| `--extension-mime-request-handling=always-prompt-for-install` | ungoogled's switch: a CRX link asks to install it. chromium-web-store needs it |
| `--silent-debugger-extension-api` | no infobar while the Playwright extension uses `chrome.debugger` |

Pages cannot see launch switches.

**Extensions.** Nix seeds one extension, once:
[chromium-web-store](https://github.com/NeverDecaf/chromium-web-store)
1.5.5.4 (ID `ocaahdebbfolfmndjeplogmgcagdmblk`). The layer links an
external extension descriptor into
`/run/current-system/sw/share/chromium/extensions/` (nixpkgs moves
Chromium's `/usr/share/chromium/extensions` there). It names a local CRX,
the flake input `chromium-web-store-crx`, as the ungoogled FAQ shows
("Installing the CRX file", option 4). An `external_update_url` would not
work: ungoogled removes the extension update check, so it would never
fetch. Chromium installs the seed at the next start and keeps any newer
version. The `onepassword` layer seeds the 1Password extension the same way
(see "1Password" below). Simon installs and updates every other extension
in the browser: open a Chrome Web Store page and use "Add to Chromium". chromium-web-store
updates itself the same way, so the pin never needs to move. Uninstalling
the seed in the browser is final for the profile.

**Policies** (`/etc/chromium/policies/managed/extra.json`, so Chromium
says "Your browser is managed"):

| Policy | Value | Why |
|---|---|---|
| `DefaultCookiesSetting` | 1 (allow) | Keep site data across restarts. ungoogled 153 clears it only with its `clear-data-on-exit` flag, which is off; turning that flag on still clears everything |
| `WebRtcIPHandling` | `default_public_interface_only` | ungoogled's default, `disable_non_proxied_udp`, leaves calls only TCP relays. This keeps UDP for Teams and Meet and hides local addresses |
| `SpellcheckEnabled`, `SpellcheckLanguage` | on, `en-US` | The dictionary is `hunspellDictsChromium.en_US`, linked by hjem to `~/.config/chromium/Dictionaries/en-US-10-1.bdic`; nothing is fetched |
| `SpellCheckServiceEnabled` | off | No Google spelling service |
| `MetricsReportingEnabled` | off | |
| `SearchSuggestEnabled` | off | |

**App windows.** `web-app <url>` opens `--app=<url>` in the running browser,
so the window has no tab strip or address bar and shares Simon's
sign-ins. Denial's launcher lists each app in `modules/desktop/browser/web-apps.json`
(Reddit, YouTube Music, Forgerie); `modules/desktop/browser/_lib/web-apps.nix` makes the entries
and icons for this layer and for Myoko's. Add an app there.

**AI control.** Agents drive Simon's real browser through Microsoft's
[Playwright extension](https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm)
and Playwright MCP in extension mode. Simon installs the extension from
its store page. `browser-mcp` on asama runs `npx @playwright/mcp@latest
--extension` with this browser. It must run on asama: it opens the
extension's connect page with the local browser, and the extension reaches
the server on localhost. Agents on other hosts run it over SSH stdio, so
no port is open and SSH keys are the access control. The MCP entry (the
`mcpServers` format):

```json
"asama-browser": {
  "type": "stdio",
  "command": "ssh",
  "args": ["-F", "/dev/null", "-o", "BatchMode=yes", "simon@asama", "browser-mcp"]
}
```

On the first browser tool call the connect page opens on the phone; Simon
picks the tabs or tab group the agent may use and approves. The agent can
then reach only those tabs and the tabs it opens. To skip the approval,
put the token from the extension's Manage clients page in
`~simon/.config/playwright-mcp/extension-token` (mode 600) on asama;
`browser-mcp` reads it. Anyone who can SSH in as simon can then drive the
browser without a prompt. The token stays out of git.

Google sees store traffic: installing or updating an extension from the
Chrome Web Store, and chromium-web-store's update checks, send extension
IDs (the Playwright extension's too) to Google's update servers. Nothing
else in this setup tells Google that automation is in use.

## 1Password

The 1Password desktop app, the `op` CLI and the 1Password extension in
ungoogled-chromium, connected to the app (the `onepassword` layer,
`modules/desktop/browser/onepassword.nix`, since 2026-12-14; Simon: "1password installed
with chrome"). Simon signs in himself; nothing in the flake holds an
account or secret.

**App.** nixpkgs' `programs._1password-gui` (1Password 8.12.34; nixpkgs
builds it for aarch64-linux from 1Password's arm64 tarball) with
`polkitPolicyOwners = [ "simon" ]`, so system authentication can unlock
it, and `programs._1password` for `op`. Both are unfree; the layer allows
only `1password` and `1password-cli`. The app is Electron: the nixpkgs
wrapper adds `--ozone-platform-hint=auto` when `NIXOS_OZONE_WL` is set,
and Denial's session sets it (`modules/devices/denial/_session/denial.nix`), so it runs
as a native Wayland client. Its desktop entry (`1password.desktop`) is in
`/run/current-system/sw/share/applications`, where Denial's launcher finds
every app.

**Extension.** The layer seeds the store CRX of the 1Password extension
(ID `aeblfdkhhhdcdjpifhhbdiojplfjncoa`, 8.12.48.25, flake input
`onepassword-extension-crx`) through an external extension descriptor, as
it seeds chromium-web-store. Chromium installs it at its next start;
chromium-web-store then shows its updates. The usual managed route,
`ExtensionInstallForcelist` with the store update URL, does not work in
ungoogled-chromium: its `disable-webstore-urls.patch` removes the start of
every update check (`ExtensionDownloader::DoStartAllPending`), and a
forced install is an update check. The CRX URL is a Chrome Web Store blob
named for the version. If Google drops it, a fresh store without the CRX
cannot fetch the input; take a new one from
`https://clients2.google.com/service/update2/crx?response=redirect&prodversion=153.0&acceptformat=crx3&x=id%3Daeblfdkhhhdcdjpifhhbdiojplfjncoa%26uc`
and change `extension.version`. `checks.onepassword` reads the ID (from the
CRX3 header) and the version from the pinned CRX.

**Browser integration.** The extension talks to the app through
`1Password-BrowserSupport`, a native messaging host. Two files make it
work with this browser:

| File | Content | Why |
|---|---|---|
| `/etc/chromium/native-messaging-hosts/com.1password.1password.json` | `path`: `/run/wrappers/bin/1Password-BrowserSupport`; the six extension origins that BrowserSupport 8.12.34 accepts | Chromium's system directory for native messaging hosts. The wrapper is the setgid `onepassword` copy that `programs._1password-gui` makes. The app also writes `~/.config/chromium/NativeMessagingHosts/com.1password.1password.json` when it starts; Chromium prefers that user copy |
| `/etc/1password/custom_allowed_browsers` | `chromium` | BrowserSupport trusts a browser by its binary name. ungoogled-chromium runs as `.../libexec/chromium/chromium`. BrowserSupport ignores the file unless only root can write it (its log says so), so it is a root-owned copy (mode 0755, as on the NixOS wiki's 1Password page), not a store link |

Sources: 1Password, "Connect additional browsers to the 1Password app"
(<https://support.1password.com/additional-browsers/>, Linux: the binary
name in `/etc/1password/custom_allowed_browsers`, then quit and reopen
1Password); the `custom_allowed_browsers` example in 1Password's
tarball; nixpkgs `nixos/modules/programs/_1password-gui.nix` (the
wrapper); the strings in the 8.12.34 binaries (the six origins, the
root-only check, the NativeMessagingHosts directories the app writes).

**Simon's steps.** Open 1Password from the launcher and sign in. In its
Settings > Browser, turn on "Integrate with 1Password browser extension"
(on by default). Restart the browser once after the deploy, so it installs
the seeded extension; the extension then shows the app's lock state.
Then unlocking the app unlocks the extension.

## Droidloom

[Droidloom](https://github.com/denialwm/droidloom) runs Android 17 apps as
Denial windows (`modules/devices/asama/_system/droidloom.nix`, on since 2026-12-14).
Only asama sets `mountainous.nx809j.droidloom.useFilum`. Its runtime and
image (0.1.0-68) come from `recompithecus/filum` (`local/application-installer`),
tag `integration/2026-12-19-35168ea593ee`. The app menu reads `application.installer`
from `application_details` to open the installing store (denialwm/droidloom#170).
The image supplies `services.jar` and the runtime supplies its strict reader.
Update both `asama-droidloom-*` inputs together and record the package
SHA-256s in `modules/devices/asama/_system/droidloom/filum.json`.

The base (0.1.0-49) and Google apps (4.9.20260513-49) still come from upstream.
With `useFilum` off, all four archives come from upstream (`droidloom-arch-*`,
hashes in `release.json` from `aarch64/droidloom.db`). Stop Droidloom as simon
before switching the system, then start it again. The phone needs no reboot.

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

Not ported yet (modules/devices/asama/_system/README.md): `nx809j-droidloom-uplink`
(Android has only its Wi-Fi-typed link `dlh1000`; no metered mobile link),
`71-nx809j-rt-boost.conf`, `nx809j-media-key` and
`50-nx809j-bluetooth-music.conf`.

### Tailnet names

Android apps resolve tailnet names (Sennit reaches
`matrix.hummingbird-lake.ts.net`) through the host table
`ip droidloom_tsdns` (`modules/devices/asama/_system/droidloom/tailnet-dns.nix`, on
since 2026-12-19). The cell's DHCP lease lists MagicDNS (100.100.100.100)
first, then 1.1.1.1 and 8.8.8.8. Android's private DNS is "automatic":
its DoT to 1.1.1.1 and 8.8.8.8 and DoH to dns.google validate, and Android
then asks only them, so tailnet names fail. Droidloom has no DNS option, so
the table refuses the cell's DoT (port 853) and its DoH to 1.1.1.1,
1.0.0.1, 8.8.8.8 and 8.8.4.4, and sends its plain DNS (port 53) to
MagicDNS. It is in the boot ruleset, so it exists before Android starts.

Costs: with tailscaled down, the cell has no DNS at all; the cell cannot
use HTTPS to those four addresses. Check it:

```sh
nft list table ip droidloom_tsdns
adb -s 10.177.0.2:5555 shell ping -c1 matrix.hummingbird-lake.ts.net
adb -s 10.177.0.2:5555 shell dumpsys dnsresolver | grep -A6 'DoT configuration'   # status{fail}
```

Off: `mountainous.nx809j.droidloom.tailnetDns.enable = false`.

## Tablet monitor

The Galaxy Tab S11 Ultra is a wired monitor for the phone
(`modules/devices/asama/_system/tablet-monitor.nix`, details and measurements in
`modules/devices/asama/_system/tablet-monitor/README.md`). Moreland captures a Denial
output, the Adreno converts it to NV12, and the Iris encoder produces
HEVC. ADB carries it to the tablet's hardware decoder. Nothing
runs in software. Plug the tablet into the dock, or into the phone and
run `nx809j-usb-host`. `moreland.service` starts by itself. It
mirrors DSI-1 today; Denial's extended output HEADLESS-1, with touch and
pen bound to it, is `mountainous.nx809j.tabletMonitor.virtualOutput`
(off: it is static and would make the phone act docked without the tablet).

## Dock link

The TB4 dock gives DisplayPort 2 lanes at HBR2 through an LTTPR retimer
(the other 2 lanes carry USB 3): 8640 Mbit/s. The dock monitor's
2880x1800 at 60 Hz (kernel patch 0013) needs 8107 of them, 94%, by the
kernel's own count (`2880x1800 at 24 bpp needs 8107 of 8640 Mbit/s`). On
2026-12-15 one dock failed link training three times (`link training of
LTTPR(s) failed`) and the next one trained; whether the margin caused it
is not known.

`modules/devices/denial/_session/denial/outputs.conf` asks for `DP-1=608,0,50`: the
monitor right of the panel, at its native resolution and the refresh
rate nearest 50 Hz. Denial otherwise takes the fastest rate at the native
size (`select_output_mode`). The monitor's own 50 Hz timing exists
(deniald listed 50 among DP-1's rates on 2026-12-15); its pixel clock is
not yet read, so its margin is not known. With the 100 Hz timing's
blanking (3040x1852) it would need about 6760 Mbit/s, 78%. The next dock
logs the real figure.

The cost: 50 Hz instead of 60 on this monitor. Windows and the cursor
move less smoothly; video at 24, 25 or 50 fps shows more evenly, at 30 or
60 fps less so. Lower resolution (2560x1600 at 60 Hz) would keep 60 Hz,
but its mode is not known to exist on this monitor and it blurs text.

Why a refresh and not a mode: `outputs.conf` matches outputs by connector
name only, never by EDID, so any monitor on DP-1 gets the preference.
`mode=DP-1,2880,1800,50000` names a size, and a monitor without that size
makes the topology fail (`DP-1 has no mode compatible with 2880x1800`);
`DP-1=X,Y,50` names only a refresh, and Denial takes the rate nearest it at
each monitor's own native size. A monitor faster than 60 Hz then runs
nearer 50 too. The entry also fixes DP-1's place at 608,0, where Denial
puts it anyway beside the upright panel. Settings writes the same kind of
place (and a full `mode=`) for every output whenever it applies a layout.

The file is only the first session's default: once
`~/.local/state/denial/outputs.conf` exists, the login shell starts Denial
with it, and asama's has existed since 2026-12-13 (`DSI-1=0,0`,
`mode=DSI-1,1216,2688,144000`, `scale=DSI-1,2`). The new line reaches the
phone only when that file is reset or the line is added to it before
Denial starts. Resetting it loses nothing today: 144 Hz is the panel's
fastest mode, which Denial picks without the line.

## Dock and DisplayPort

Simon docks and undocks while the phone runs. Done means 10 dock and
undock cycles in a row with the monitor lit every time and no reset; that
has not been run yet (test plan below).

What the journals show (boots -6 to -1 of 2026-12-15, read 2026-12-16):

| Boot | Plug | Result |
|---|---|---|
| -6 | hotplug at 11146 s | trained |
| -5 | at boot (35 s), then hotplug at 268 s | trained, trained |
| -4 | hotplug at 553 s, then at 8683 s | trained; failed, reset 22 s later |
| -3 | at boot (30 s) | trained |
| -1 | hotplug at 502 s (50 Hz) | failed, reset 9 s later |

So hotplug works three times in five; it is not "cold plug works, hotplug
fails", and 50 Hz did not help, since 8107 of 8640 Mbit/s is not the
cause. A failed plug looks the same each time: 2.5 s into the first
attempt, `link training #1 (or #2) on phy 1 failed. ret=-5`, an AUX error
on the dock retimer's own registers (phy 1 is the LTTPR), then two more
attempts at lower rates fail the same. `Unexpected DP AUX IRQ 0x01000000
when not busy` is bit 24, `DP_INTR_PLL_UNLOCKED`: the source PHY's PLL
unlocking as the driver powers the PHY off between attempts. It is a
side effect, not the cause. A good plug trains in 0.4 s. Turning the
panel off in the same commit (Monitor only) is not the cause either: boot
-3 did it and trained, and boot -1 failed with the panel on.

The kernel's two faults, read from the driver (Reixo0/linux nx809j,
`drivers/gpu/drm/msm/dp/`):

- The LTTPR is set to non-transparent mode once, at HPD, and trained at
  the next atomic enable. Nothing sets the mode again, so a retimer that
  reset in between (the dock is starting its USB hub and Ethernet at the
  same time) fails every attempt. i915 sets the mode again right before
  each training (`intel_dp_start_link_train()`).
- After a failed enable, `.atomic_enable()` leaves `power_on` false, and
  the next disable (deniald's commit after the undock) runs
  `msm_dp_ctrl_off_link()` on link registers whose clocks are off. On
  Glymur that reset the SoC; here it is the reset on undock (inferred:
  the journal ends before any log of it, and pstore is empty).

Kernel patches (nixos-nx809j `pkgs/kernel/patches`; in `lib/nx809j/kernel/patches` until 2026-12-16):

| Patch | Source | Fixes |
|---|---|---|
| 0018 | drm/msm 190629f1cdcd "skip the link teardown after a failed enable" (msm-next, next-20261215) | the reset on undock after a failed plug |
| 0019 | drm/msm 316f1496d730 "skip sink requests while the mainlink clocks are off" (msm-next, Cc stable) | an IRQ_HPD from the dock while the link is down wrote unclocked registers; the same hang class |
| 0020 | ours, not upstream: "set up the LTTPRs again before link training" | runs the LTTPR mode sequence again right before training; when the retimer's PHY still fails, trains the monitor through it in transparent mode in the same attempt |

No drm/msm or linux-next commit up to next-20261215 retries or falls back
for LTTPRs; 0020 is the smallest change that does what i915 does.

deniald (`local/monitor-only`, above) turns a monitor whose flips carry
no scanout time off and lights it again 3 s later, at most twice. That
stops 60+ DPU vblank timeouts on a dead link, and the retry modesets again,
which runs 0020's training again.

The kernel patches need a reboot into the new generation; the deniald
change needs only a Denial restart. Take them together, through the
reboot: on the old kernel, deniald turning a failed DP-1 off runs the
unclocked teardown and resets the phone, as an undock does today.

Test plan, after the reboot, each step with
`journalctl -k -f | grep -E 'DP-1|LTTPR|link train|msm_dp'` open:

1. Cold plug: boot docked. Expect `link trained`.
2. Hotplug 3 times, waiting until the monitor shows the desktop, then
   undock. Expect `link trained` each time and no reset.
3. Hotplug 10 times in a row (Simon's acceptance). Count the plugs that
   log `training the sink with the LTTPR(s) transparent`: they show 0020's
   fallback working; any `Failed link training` is a failure.
4. Undock during a failure: when a plug shows no picture (no `link
   trained`), undock within 10 s. Expect deniald's `turning it off and
   trying it again later` and no reset. Nothing forces a failure on
   demand; this step waits for a plug that fails.
5. Controlled retrain, to tell a retimer that was not ready from one that
   never trains: after a failed plug, turn DP-1 off and on in Settings,
   Monitor, at least 5 s after the plug (deniald's retry does the same 3 s
   after the failure). A training that then succeeds says the retimer was
   not ready at HPD time. Run this only on the new kernel: on the current
   one, turning a failed DP-1 off is the unclocked teardown that resets
   the phone.

## Audio

WirePlumber 0.5 picks the default output and input by itself, docked and
undocked. It runs as simon's user service. The policy has four layers
(`modules/devices/asama/_system/audio-policy.nix`):

1. **Simon's choice first.** WirePlumber's default-nodes state is on
   (`node.restore-default-targets`, the 0.5 default; the task's name
   `stream.restore-default-targets` does not exist in 0.5.17). A choice made
   in a sound panel or with `wpctl set-default` is stored in
   `~/.local/state/wireplumber/default-nodes` as
   `default.configured.audio.sink`. Earlier choices stack below it as
   `default.configured.audio.sink.0`, `.1`, and so on, newest first. When
   a device comes or goes, the current choice wins if it is present (bonus
   30000), else the newest present earlier choice (bonus 20000 and less).
   Only when no stored choice is present do the class rules decide.
2. **Class rules** set `priority.session` from what a device is, never from
   its name. A larger value wins.

   | Outputs | | Inputs | |
   |---|---|---|---|
   | 2000 | USB or Bluetooth, playback only | 2500 | USB |
   | 1500 | USB or Bluetooth that also captures | 2010 | Bluetooth (WirePlumber's fixed value) |
   | 1000 | built-in jack (WirePlumber's own value) | ~1700 | built-in mics (WirePlumber's own value) |
   | 728 | built-in speaker (WirePlumber's own value) | 1000 | webcam microphone |
   | 200 | display audio (HDMI, DisplayPort) | | |

   USB is `alsa.driver_name = snd_usb_audio`; display audio is a
   `device.profile.name` with HDMI or DisplayPort; a webcam is
   `device.form-factor = webcam` (udev sets it for a USB device with a video
   interface). "Also captures" means any profile of the device has an
   `Audio/Source`. Rules see one node at a time, so a small Lua hook
   (`audio-policy.lua`) checks the device and takes 500 off such outputs
   before WirePlumber ranks them.
3. **USB names.** `audio-usb-names.rules` (udev) names a USB sound card by
   its own product string when the USB ID database names another product.
   The Audioengine 2+ shares its IDs with an Mpow headset in the database.
4. **The never-use list**, `modules/devices/denial/_session/denial/audio-never.json`: these
   nodes are never created.

   | Entry | Match |
   |---|---|
   | Built-in headphones output | `node.name = alsa_output.platform-sound.HiFi__Headphones__sink` |
   | The monitor's speakers (USB-C/DisplayPort audio) | `node.name = alsa_output.platform-sound.HiFi__HDMI__sink` |
   | Shure X2u output (its mic stays) | `node.name ~ alsa_output\.usb-Shure_Incorporated_Shure_Digital-.*` |

What it does:

- Docked: the Audioengine 2+ (USB, playback only, 2000) is the output and
  the Shure X2u (USB, 2500) is the input. Undock and the built-in speaker
  and mic take over; dock again and the Audioengine returns, through the
  stored choice or through the class rules.
- Undocked: Bluetooth or USB-C headphones win over the speaker. The
  3.5 mm jack is on the never-use list, so wired headphones there are not
  used.

### Add a never-use entry

1. Find the node's stable name: `wpctl inspect <id>` and read `node.name`
   (not `node.description`, which is for people).
2. Add `{ "what": "...", "match": { "node.name": "..." } }` to
   `audio-never.json`. A value starting with `~` is a regular expression,
   for a name with a serial or a profile in it. A Bluetooth node needs
   `"monitor": "bluez"`. Matching on `node.description`,
   `device.description` or `node.nick` fails evaluation.
3. Deploy, then `systemctl --user restart wireplumber` as simon.

### Reset the remembered choice

`wpctl clear-default 0` as simon clears the output choice (`1` is the input,
no number clears all). It also erases the history of earlier choices: in
0.5.17 a cleared choice stores an empty stack. Removing
`~/.local/state/wireplumber/default-nodes` while WirePlumber is stopped does
the same. To set a choice for a device that is not plugged in:
`pw-metadata 0 default.configured.audio.sink '{ "name": "<node.name>" }' Spa:String:JSON`.

## NPU

The NPU is the CDSP, a Hexagon v81 DSP with its tensor unit (HTP). It is
a native part of the phone since 2026-12-16: nixos-nx809j's
`hardware.nx809j.npu` (its docs/npu.md), enabled in `modules/devices/asama/nx809j.nix`
with `qnn.enable` and `users = [ "simon" "korri" ]`.

- Kernel patch 0021 boots the CDSP with the phone's own `cdsp.mbn`;
  Qualcomm's fastrpc 1.0.10 runs `cdsprpcd` and the stock FastRPC shells.
- Qualcomm's QNN runtime (QAIRT 2.53, from the `onnxruntime-qnn` 2.9.0
  wheel) is in `/run/current-system/sw/lib/qnn` (and `/usr/lib/qnn`), the
  v81 skeleton on `ADSP_LIBRARY_PATH` in every session and service.
  Unfree (Qualcomm's licence): never in a cache, like the rest of asama.
- `python3` has ONNX Runtime 1.27.1 and its QNN execution provider.
- Phonewave's npud (from `recompithecus/phonewave`, `local/npud-socket-path`,
  until denialwm/phonewave#63) serves `@denial-npud` and
  `/run/npud/socket` (0660, group `fastrpc`). Korri's nested sandbox
  blocks abstract sockets (EPERM), so games reach npud only by the path.
  It does FSR 4 upscaling and RIFE 4.22-lite frame generation
  (`npud.frameGeneration.enable`, weights built by Nix, MIT and CC-BY).
- simon and korri are in group `fastrpc`, which opens `/dev/fastrpc-cdsp`
  (from the next login; a running session keeps its old groups and
  environment). `/dev/fastrpc-cdsp-secure` stays root's.

Check it, as simon:

```sh
nx809j-npu-status            # all checks, npud PING; exit 1 on a failure
nx809j-npu-onnx-demo         # a conv network on the HTP and the CPU
npud-test WEIGHTS.bin - - 960 540 20   # any 131072-byte file as weights
```

Result on 2026-12-16 (system `az5mhzyf`), as simon in a new SSH login:
`nx809j-npu-onnx-demo` ran on `QNNExecutionProvider` with CPU fallback
off, 3.37 ms per run against 37.96 ms on the CPU (11.3x); QNN's profile
counted 51 HTP executions, accelerator median 2476 us, 8 HVX threads;
outputs differ by at most 0.011 (the HTP runs FP16). `npud-test` with
random weights: PING ok (protocol v2), FSR 4 960x540 session made in
2985 ms, 2.54 ms per run. `nx809j-npu-status`: every check ok, frame
generation off.

`fastrpc_test -d 3 -U 1 -t linux -a v75` (as root): calculator and
multithreading pass; hap_example's HAP_mem part fails with `0x4e`. That
part needs a DSP-side DMA-handle map (linux-perpetua's
`FASTRPC_DMA_HANDLE_REVERSE_RPC_CAP`) that the mainline driver lacks. The
QNN HTP does not need it: ONNX Runtime and npud's zero-copy dma-bufs run
on our kernel.

### Frame generation in Korri's Gamescope

Korri's Gamescope (korri-os/plugins patch 0010, f760c8e) shows a 30 fps
game at 60 Hz with RIFE frames from npud. It is off by default and
turns on per game:

```sh
korri launch-settings set '@korri:gamescope/default.enabled=true' --game super-mario-64 --release usa-ghostship-74828c5
korri launch-settings set '@korri:gamescope/default.plugin.video.npu-interpolate=true' --game super-mario-64 --release usa-ghostship-74828c5
```

It engages only while the game commits at about 30 fps and shows frames
plain when npud, the weights or a run in time is missing. The first
launch waits about 9 s for npud's graph compile. Gamescope reaches
asama as a plugin folder, not through the `korri-asama` pin:
`korri-plugin-dev plugins/gamescope --install @korri --host asama`
(installed 2026-12-16, program `3rzhm166`). Both settings above are set.

Measured 2026-12-16 (Ghostship, 1216x2688, outside a Korri launch):
300 of 300 game frames per 10 s interpolated, one vblank (16.7 ms)
added latency, NPU 3.0 ms per frame, NPU zone 62 °C after 10 min
(44–46 °C plain), 4 late runs in 7 min; about 9% of paints stay two
vblanks (cause unknown). Battery power not measured (charging). From
inside `korri-nested-sandbox`, as korri, `/run/npud/socket` connects and
`@denial-npud` gives EPERM (system `yycl9vkp`).

Not here: denial-gaming's `denial-ffx`, the client of npud. It bridges
FSR 4 in Windows DX12 games under Wine or Proton (its DLL shims and its
Vulkan layer), with FEX for x86 games; asama has no Wine, Proton, Steam
or FEX, so the layer would have nothing to serve.

## Clock and Phone

denial-apps' Clock (since 2026-12-24) and Phone (since Denial 0.7.12)
(`modules/devices/denial/_session/denial/clock-messages.nix`), from flake input
`asama-clock-messages-apps`.

Clock's alarms live in `denial-clockd`, a user service of the graphical
session; `denial-clock-wake`, a system service with `CAP_WAKE_ALARM`, arms
the RTC. asama does not suspend (`hardware.nx809j.sleep.suspend` is off with
Perpetua), so today an alarm needs only `denial-clockd` and sound. With
suspend on it would not be safe: `nx809j-sleep` turns the kernel's alarm
timers off as wakeup sources and sets the RTC for Android's alarm clocks
alone. An assertion refuses to build that until `nx809j-sleep` reads
`/var/lib/denial-clock-wake/wakes.json` too. An alarm plays at Denial's alarm
volume (`sound.alarmVolume`, never under 15%), whatever the media volume is:
`denial-clockd` rings with `denial-sounds`, which is in its PATH for that. A
repeating alarm that is more
than 5 minutes late (the phone was off) is dropped without a notice.

Phone is one app for calls, texts and contacts, where Calls and Messages were
two (`phone.nix`). It keeps the desktop id `org.denialwm.Calls`, so the place
of the Calls icon stays; the entry of Messages is gone, so an icon of it on the
home screen has no app any more. `calls` and `messages` still start it, and `messages` opens the
texts: Whomever's call button runs `calls`. Favourites stay in
`~/.local/state/denial/calls`, drafts, pins and unread marks in
`~/.local/state/denial/messages`, contacts in `~/.local/share/contacts`.

Phone reads and marks dmail's store, as Whomever does: a text read, deleted or
blocked in one is so in the other. It marks a text read only while its window
is in front and the phone unlocked. `messages-notifier` is left out, because
Whomever notifies already.

    systemctl status denial-clock-wake
    systemctl --user status denial-clockd        # as simon
    journalctl --user -u denial-clockd -b

## Modem: dmail

Since 2026-12-17 Phonewave's dmail owns the modem in place of
ModemManager (nixos-nx809j `hardware.nx809j.modem.stack = "dmail"`, its
default; nixos-nx809j docs/modem.md). It runs mobile data on
`rmnet_data0` (IPv4 and IPv6, with nixos-nx809j's IPv6 patch,
denialwm/phonewave#66), SMS, VoLTE registration and the modem's GNSS.
GeoClue reads its NMEA socket `/run/dmail/nmea.sock`. Droidloom's Android
apps read `org.dmail.Location1`, the only location source Droidloom has.
The port's `nx809j-gnss` bridge and clatd no longer run.
`modules/devices/asama/_system/modem.nix` holds the carrier's part: the APN
`fast.t-mobile.com`, and simon in group `dmail`, which Denial's status bar,
Droidloom and Messages need to call dmail.

```sh
journalctl -u dmail -b
busctl get-property org.dmail /org/dmail org.dmail.Modem1 State Technology Signal Operator Ims
busctl get-property org.dmail /org/dmail org.dmail.Data1 State Address Dns Drops
busctl get-property org.dmail /org/dmail org.dmail.Location1 State Position SatellitesUsed
```

Back to ModemManager: set `hardware.nx809j.modem.stack = "modemmanager"`
in `modules/devices/asama/_system/modem.nix` (that file then brings back the
NetworkManager profile and clatd), and reboot, or delete `rmnet_data0`
after the switch. dmail reports the operator as the network's name
("BSTM" here), where ModemManager showed "T-Mobile".

## Hardware status (audit of 2026-12-01)

Checked on the phone; "verified" means seen working on asama, not in the
port's README.

| Part | Status | Evidence, or what it needs |
|---|---|---|
| GPU, speakers, mic, Bluetooth | verified | Simon uses them daily |
| Wi-Fi 5 GHz | verified | HE 80 MHz, 1200 Mbit/s link, -37 dBm |
| Wi-Fi 6 GHz, regulatory domain | verified (US) | Booted 2026-12-01: phy#0 reports `country US: DFS-FCC` (kernel/asama.config options, network.nix sets US, owner decision). Abroad, change the country |
| Wi-Fi power save | off, Denial locked out | broadcast ARP lost in power save (network.nix); NetworkManager sets `wifi.powersave=2` and `iw` reports power save off. Denial sets `power_save_allowed` to 1 whenever every screen is dark. A udev rule keeps it 0 and root's (denial-access.nix); deniald then logs `could not change Wi-Fi power save error=Permission denied` (log spam reported as denialwm/denial#410). The lock is harmless and stays. It does not fix the s2idle resume failure, and Denial is not its cause: boot -3 logged `qcom-pcie 1c00000.pcie: PM: failed to resume noirq: error -110` at 17:59, 18:01 and 18:05 MST with the attribute held at 0 and deniald's write refused (EACCES), and boot -4 failed on 0.6.12. With power save already off, Denial's write was probably a no-op. The failure (resume_noirq -110, then ath12k `failed to wakeup from wow: -110` and WMI timeouts) is the CESTA D0 vote that is not served at resume; kernel patches 0022-0025 ("Radios dead after sleep" below). A dead ath12k comes back without a reboot: `modprobe -r ath12k_wifi7; echo 1 > /sys/bus/pci/devices/0000:01:00.0/remove; echo 1 > /sys/bus/pci/rescan`; a module reload alone does not |
| s2idle sleep, wake on Wi-Fi | verified | nx809j-sleep slept 28 times in 3 min off the dock; ping and SSH woke it; power key woke the panel at once (retain=0) |
| Sleep failures | fix deployed, sleep test pending | dw9785 (camera OIS, i2c 8-0024) failed suspend with -16 (`cam_cc_cam_top_ahb_clk` stuck off) because WirePlumber's libcamera monitor held its subdev open from boot. That monitor is off (denial-camera.nix) and dw9785 loads again (the cameras need it); a sleep while a camera streams is untested |
| Sleep while docked | blocked on purpose | A forced s2idle on the TB4 dock woke after 4 s, the dock's hub failed (error -108), deniald crashed and the phone reset (2026-12-01). A sleep lock holds while a USB-C partner is attached (denial-sleep.nix) |
| Mobile data (dmail), IPv4 and IPv6 | verified 2026-12-17 | dmail on `rmnet_data0`: `192.0.0.2/27` (native IPv4) and an IPv6 /64 on `fast.t-mobile.com`. With Wi-Fi off: ping 1.1.1.1 and 2606:4700:4700::1111, ifconfig.co over both families, names resolved, Tailscale SSH held. No 464XLAT needed; clatd runs only with ModemManager |
| Mobile data through sleep | verified (dmail) | three forced s2idle cycles (`rtcwake -m freeze -s 20`): modem `running`, Data1 `connected`, 0 drops |
| Carrier DNS | verified | dmail gives resolved `192.0.0.30`, `fd00:976a::9`, `fd00:976a::10` on `rmnet_data0`, and marks the link as the DNS default only while its route is the best one (logged "cellular DNS: every lookup" with Wi-Fi off) |
| SMS receive | not checked with dmail | dmail's store is empty (no SMS came in since the switch); nothing was sent |
| GNSS, Linux | verified 2026-12-17 | dmail: GeoClue `where-am-i` as simon got a GNSS fix 18 s after start, indoors: ±6.5 m (Location1, 68%), 13 satellites used, 16 tracked. dmail injected the time and the XTRA file (46 KiB, 168 h). GeoClue first reports Wi-Fi/IP (±25 km) |
| GNSS, Android (Droidloom) | after the next reboot | Droidloom reads `org.dmail.Location1`; its user service needs simon's new group `dmail`, which a running session does not get |
| VoLTE (IMS) registration | verified | dmail registered IMS on T-Mobile 2 s after start. Calls need callaudio and the ACDB voice profile, not here |
| Modem crash recovery | broken (upstream) | restart resets the SoC (tested 2026-12-16); disabled by udev rule. The modem crashes in sleep about once a day ("Radios dead after sleep" below) |
| Battery, charge limit 70-80 %, thermals | partly verified | battmgr, 276 cycles, 87 % of design capacity. The stored 70-80 % limit was reported but never sent to the charger firmware; device.nix now sends it when the battery appears. Not yet seen holding at 80 % |
| Fan and pump | heat policy running, queue heat test passed | Booted 2026-12-01: the case zone has its 14 trips and the fan follows it (level 7 at 36-39 °C, about 8200 RPM). The dock heat test (case at or below about 48 °C, battery below 45 °C, few fan changes) is still to run (docs/decisions/asama-heat.md) |
| USB-C host, DP alt mode | verified | TB4 dock: 2880x1800 display, 10 Gbit/s hub, 2.5 GbE. The dock monitor (YMK EM160TP-A) lists 2880x1800 only at 50/100/120 Hz; kernel patch 0013 adds 60 Hz for it, running at 337.8 MHz and 24 bpp with a clean picture (Simon, 2026-12-01). That uses 8107 of the link's 8640 Mbit/s, and on 2026-12-15 the link failed to train twice in five hotplugs, at 60 and at 50 Hz; the cause is the dock retimer's training, not bandwidth ("Dock and DisplayPort" below) |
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
| Fingerprint | blocked | Works only on the ABL boot (TA loads, calibration=1 in Canoe mode 2, 2026-12-17), which resets in s2idle while secure storage runs; off for now |
| NFC (ST54L) | untested | driver binds, nfc0; no neard |
| CDSP (NPU) | verified (FastRPC) | Boots since 2026-12-16 (kernel patch 0021); calculator and multithreading pass on an unsigned process, hap_example's HAP_mem part fails ("NPU" above) |
| pm8010, pmd802x | broken (upstream) | SPMI transaction failed at probe |
| IR, Hall | not present | no device |
| Headset jack buttons | untested | no headset at hand |

## Radios dead after sleep (2026-12-16)

Two separate faults. Both start in an s2idle sleep of nx809j-sleep, and
both last until a reboot. Evidence: the journal of boots -22 to -1 on
2026-12-16 (2026-12-13 to 2026-12-16).

### Wi-Fi dead after sleep

Cause: at resume, the CESTA D0 vote for the Wi-Fi PCIe link is not
served. The kernel logs `CESTA vote 1 failed: -110`, then `CESTA D0 vote
did not complete: ... 1088 80000020 ... switch pending` (state machine at
pc 0x20) and `qcom-pcie 1c00000.pcie: PM: failed to resume noirq: error
-110`. ath12k then times out on every WMI command. nx809j-sleep reloads
the driver every 300 s; the firmware boots again (QMI and calibration
work), but WMI still times out. The phone stays awake with "Wi-Fi fault"
until the reboot.

This happened once in 9 of 20 boots. In 7 of the 9, Wi-Fi never came
back, and the boot ended (a reboot) 7 to 106 minutes later; the
overnight one (boot -19) lasted 7 hours. The other ath12k fault, `failed
to wakeup from wow: -110` without a CESTA failure, recovers by itself in
about 30 s (patch 0316 of the port, already in our pin).

Fix: kernel patches 0022-0025, from the port's kernel after our pin.
0025 (c96958edb) describes this exact failure: on a D0 vote timeout it
restarts the CESTA state machine and votes again. Look for `CESTA: D0
served ... after SM restart` (worked) or `D0 still not served after SM
restart` (did not).

The ath12k patches of the port (0309, 0313-0320) are already in our pin
8ad4fba.

### Modem crash in sleep

The modem firmware asserts: `lte_rrc_llc.c:8588:Assert 0 failed:
DS_3GPP_BEARER_SWITCH_COMPLETE_IND not rcvd from DS in 2600ms`. Seen in 10
of the 17 boots from 2026-12-14 to 2026-12-16 (boots -17 to -1), once per
boot. Each time the phone was in an s2idle sleep of 21 to 389 s, and the
crash woke it (`4080000.remoteproc` in the wakeup sources). The phone
sleeps only 2 to 4 % of a boot, so sleep is the trigger. IPA wakeups were
on for 3 crashes and off for 7: nx809j-sleep's IPA wakeup does not
prevent it. The port's nx809j-sleep notes the same crash once.

Modem recovery is off (80-nx809j-modem-recovery.rules: a modem restart
resets the SoC, the port says the same), so the modem stays `crashed`.
Tested 2026-12-16 15:31 with the modem running: `echo enabled` to its
`recovery`, then `echo 2 > /sys/kernel/debug/remoteproc/remoteproc1/crash`
(a fatal error). The remoteproc went to `crashed`, and about 5 s later the
phone hard-reset; the journal ends at the crash report. Keep the rule.
Reported on Reixo0/nx809j-mainline#9, with the QRTR stall that a crashed
modem causes (nx809j-modem-crashed-stop works around it at shutdown).
The port has no fix. Open: what the modem's data task waits for from a
sleeping APSS (inferred: IPA, which Linux powers off in suspend).

### Hard reset at s2idle entry (open)

The phone resets while it enters s2idle: the journal ends at `PM: suspend
entry (s2idle)`, with no pstore record and no modem crash before it. Two
samples:

| Boot | Path | Kernel | When | s2idle entries before |
|---|---|---|---|---|
| -14 of 2026-12-17 | Mu (ESP dispatcher) | pin 8ad4fba + 0001-0025 | 2026-12-15 23:15:51 | 235 |
| ABL test boot | ABL (recovery_a Mu, Canoe mode 0) | + 0026-0029 (fingerprint, qcomtee) | 2026-12-17 13:13:34 | 17 |
| ABL boot, mode 2 | ABL (Canoe mode 2) | same | 2026-12-17 13:25:02 | 45 |
| ABL experiment | ABL (Canoe mode 2) | same | 2026-12-17 14:21:45 | 262 (see below) |

Experiment, 2026-12-17 13:55-14:23, one ABL boot: with
`goodix-secure-storage` and fprintd stopped (runtime drop-ins with an
unmet condition), 208 s2idle cycles in 21 minutes and no reset. Then
`goodix-secure-storage` alone was started (fprintd stayed off): the phone
reset about 3.5 minutes and ~55 cycles later, at a resume. Inferred: on the
ABL boot, Linux holding the QTEE listeners (0x7000 GPFS, 0x2000 RPMB) in
s2idle resets the SoC; on Mu, TzDxe holds 0x2000 and Linux's secure
storage cannot start. One run per half: suggestive, not proven. The Mu
sample of 2026-12-15 has no listener, so a second cause may exist.

No crash record: ramoops (DT `ramoops@e2000000`) logs "uncorrectable
error in header" on every boot and `/sys/fs/pstore` stays empty; 0xE2000000
is also the "RamConsole" region of Mu-Silicium's memory map (inferred:
Mu or the reset overwrites it).

Since 14:23 asama runs `bootChain.via = "mu"` and the fingerprint off, so
no reboot lands on the ABL boot. To try again: the port patches we lack
(0336 smp2p_sleepstate, 0344/0345 DDR bandwidth), or stop the listeners
around each sleep.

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
