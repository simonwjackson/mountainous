# Boot screen

Every host shows [bootvine](https://codeberg.org/wvhulle/bootvine) while it
boots and shuts down (Simon, 2026-12-16). Bootvine draws a live tree of
systemd jobs on the console, in the style of nix-output-monitor. With a
systemd initrd it starts in the initrd and survives the switch to the real
root; without one it starts in stage 2. It follows the shutdown and a resume
from hibernation, asks for LUKS passphrases in place, and shows each failed
unit with its last journal lines. Plymouth stays available per host.

The module is `modules/desktop/boot/boot-screen.nix`, in the `base` layer. The flake input
`bootvine` brings bootvine's NixOS module; each host builds the package from
its own nixpkgs.

## Options

| Option | Values | Default |
|---|---|---|
| `mountainous.bootScreen.screen` | `"bootvine"`, `"plymouth"` | `"bootvine"` |
| `mountainous.bootScreen.kmscon` | `true`, `false` | `true` in `desktop-shared`, else `false` |

- `screen = "plymouth"` turns bootvine off. Plymouth is then as it was before:
  the Platinum theme from `modules/desktop/boot/desktop-boot.nix` on `desktop-shared`, the
  `mountainous-twin` theme on `phone`, or Korri's splash on a Korri device.
- `screen = "bootvine"` turns the mountainous Plymouth theme off. An
  assertion fails the build if Plymouth is still on, for example from Korri's
  splash, so two programs never draw the boot.
- `kmscon = true` runs bootvine inside kmscon with JetBrainsMono Nerd Font
  Mono: an anti-aliased font, icons, a round spinner and powerline segments
  in the header. kmscon, its libraries and the two font files add tens of MB
  to the initramfs. kmscon needs a display driver that the initrd loads and
  that stays for the whole boot.
- `kmscon = false` draws on the kernel's virtual terminal with the console's
  bitmap font: square tree lines and `[ ]` marks.
- In bootvine mode, `boot.consoleLogLevel` defaults to 3, so the kernel prints
  only errors before bootvine starts. A host that sets its own level keeps it.

### A compositor from a tty login

| Option | Values | Default |
|---|---|---|
| `mountainous.bootScreen.handOverUsers` | user names | `[ ]` |
| `mountainous.bootScreen.handOverCommand` | read-only store path | — |

Bootvine gives the console back only at the default target, or earlier to a
`display-manager.service` that switches terminals. asama and tabs6 have no
display manager: the tty1 autologin starts Denial. Its logind session stays
inactive while bootvine holds `tty12`, and deniald aborts with a core dump
after 5 s ("logind did not activate the session"). On asama this also held
the boot for about 30 s: `korri-compositor` (wanted by `multi-user.target`)
waits for Denial's socket, and bootvine waited for `multi-user.target`.

The login therefore runs `handOverCommand` just before it starts the
compositor. The command stops `bootvine.service` (a polkit rule lets the
`handOverUsers` do that one thing), and bootvine switches back to the earlier
terminal, tty1. It does nothing when bootvine is not running or a password
prompt is pending. `bootvine-shutdown.service` is a separate unit, so the
shutdown view stays. `checks.boot-screen-tty-login` boots a VM with a slow
unit under the default target and checks that the tty1 session is active
before the default target is reached.

## Hosts

| Host | Screen | Console | Initrd | Why |
|---|---|---|---|---|
| myoko, hiyori | bootvine | kmscon | systemd | `desktop-shared`; i915 loads in the initrd; the LUKS prompt is bootvine's |
| asama | bootvine | plain | systemd | simpledrm in the initrd, msm only in stage 2 (docs/asama.md) |
| tabs6 | bootvine | plain | none | no initrd, so stage 2 only; its display driver is not checked for kmscon |
| fuji, yari, rakku, tate, unzen | bootvine | plain | systemd | headless servers |
| aka, ibuki, asama-vm | plymouth | — | scripted | Korri's compositor, below |

### Korri devices stay on Plymouth

On aka, ibuki and asama-vm, `korri-compositor` is Sway on DRM through seatd.
It is wanted by `multi-user.target`, so it starts while the boot still runs,
and it is not `display-manager.service`. Bootvine holds `tty12` in front until
the boot ends. It takes the terminal back from any switch, except from a
running `display-manager.service`; under kmscon, kmscon also holds DRM master.
Sway would then lose its VT or start on `tty12`, and Korri's screen could stay
black after the handover. These hosts also boot Korri's scripted initrd, so
bootvine would show stage 2 only. Their host files set
`mountainous.bootScreen.screen = "plymouth"`; their system closures are the
same as before bootvine.

Follow-up, not done: to move them to bootvine, make bootvine hand over to the
compositor, then test the VT in a VM. Two ways:

- make `korri-compositor` the display manager (an alias
  `display-manager.service`, as NixOS's greetd does), so bootvine waits for
  its terminal switch and hands over;
- or start `korri-compositor` only after bootvine has handed the console back.

asama and tabs6 run `korri-compositor` nested in Denial (the Wayland
backend), so it has no VT and does not conflict.

## Test

`checks.boot-screen` (`modules/desktop/boot/_tests/boot-screen.nix`) boots a QEMU machine like
myoko through this module: a systemd initrd with its GPU driver, kmscon,
slow units in the initrd and stage 2, a greetd login and a slow stop at the
shutdown. It checks that bootvine draws with the Nerd Font glyph set
(`TIER=NerdFont`), hands the console to greetd on tty1, and that Plymouth is
off. Its output holds screenshots of the initrd, stage 2, the greeter and
the shutdown.

`checks.desktop-boot` still tests both Plymouth themes for the `plymouth`
path.

```sh
nix build .#checks.x86_64-linux.boot-screen
```

## Deploy

The initrd changes, so install for the next boot and reboot. Zao builds
nothing itself; the build goes to the fleet builders.

```sh
NIX_SSHOPTS='-F /dev/null' nixos-rebuild boot --flake .#<host> --target-host root@<host>
ssh -F /dev/null root@<host> systemctl reboot
```

asama and tabs6 deploy by closure copy and `switch-to-configuration boot`
(docs/asama.md). After a reboot, `sudo bootvine health` checks the install,
and this shows which glyph set bootvine picked:

```sh
journalctl -b -t bootvine -o verbose --grep picked | grep -E 'MESSAGE|TIER'
```
