# The Galaxy Tab S6's session: Denial, as on asama
# (modules/devices/denial/_session/denial.nix), with the same package
# (modules/devices/denial/_session/denial/from-inputs.nix, built from the fork).
#
# tty1 autologins simon and the login shell runs denial-session, so Denial
# runs in simon's own logind session. No display manager. denial-session
# starts Xwayland, denial-session.target with the portal and the polkit
# agent, and keeps output changes such as rotation in
# ~/.local/state/denial/outputs.conf.
#
# GPU: Adreno 640 on msm/freedreno (Mesa 26.2.3). DENIAL_NO_VULKAN=1, as on
# asama: with the Vulkan shell, Flutter's Impeller crashed in turnip's
# tu_AllocateMemory (SIGSEGV at every start, 2026-12-15); GLES works.
# FD_MESA_DEBUG=sysmem: freedreno's GMEM rendering of Flutter's layers
# faulted in CCU on the A640 (TRANSLATION faults and a GPU hang recovery
# at each wake of the locked screen; the screen flashed between the lock
# screen and home). Korri's shell bypasses GMEM for the same reason
# (korri nix/devices/tabs6/board.nix). It costs memory bandwidth.
# mountainous.denialSession.mesaDebug holds that value for the host. Every
# program of the session inherits it. The Tab S9 Ultra (Adreno 740) clears it,
# see modules/devices/tabs9u/_lib/tabs9u/board.nix.
# /var/lib/denial-session/env (root-owned, optional, KEY=VALUE lines) is
# read before Denial starts, so a trial can change the session's
# environment without a rebuild. Move a setting that proves itself into this file.
#
# Touch works: the STMicroelectronics FTS1BA90A panel is input3, and
# deniald's touch_input audit logs samples on every boot (checked
# 2026-12-19). The session still starts unlocked (no --start-locked), a
# choice from when touch did not work yet.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  denial = import ../../../denial/_session/denial/from-inputs.nix {
    inherit pkgs inputs;
    fromSource = true;
  };
  mesaDebug = config.mountainous.denialSession.mesaDebug;
in
{
  imports = [
    {
      options.mountainous.denialSession.mesaDebug = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "sysmem";
        description = "FD_MESA_DEBUG of the Denial session, or null to leave it unset.";
      };
    }
    (import ../../../denial/_session/denial/physical-session.nix {
      inherit config lib denial;
      startLocked = false;
      setup = ''
        export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=Denial
        export DENIAL_SHELL_PROFILE=mobile DENIAL_NO_VULKAN=1${lib.optionalString (mesaDebug != null) " FD_MESA_DEBUG=${mesaDebug}"}
        env=/var/lib/denial-session/env
        if [ -f "$env" ] && [ ! -L "$env" ] && [ "$(stat -c %u "$env")" = 0 ]; then
          set -a
          . "$env"
          set +a
        fi
        state="''${XDG_STATE_HOME:-$HOME/.local/state}/denial/outputs.conf"
        if [ -z "''${DENIAL_OUTPUT_CONFIG:-}" ] && [ -f "$state" ] && [ ! -L "$state" ]; then
          export DENIAL_OUTPUT_CONFIG="$state"
        fi
      '';
    })
  ];
  services.getty.autologinUser = lib.mkForce "simon";

  systemd.tmpfiles.rules = [ "d /var/lib/denial-session 0755 root root -" ];

  # Only a first session without user output state takes these defaults.
  environment.etc."denial/outputs.conf".source = ./outputs.conf;

  environment.systemPackages = [
    denial
    pkgs.xwayland
    pkgs.foot
    # Screenshots over SSH (wlr-screencopy).
    pkgs.grim
    pkgs.wlr-randr
  ];
  services.dbus.packages = [ denial ];
  systemd.packages = [ denial ];
  # Portal routing from upstream's denial-portals.conf, as on asama.
  xdg.portal = {
    enable = lib.mkForce true;
  }
  // import ../../../denial/_session/denial/portals.nix { inherit pkgs denial; };
  # System fonts: modules/devices/denial/_session/denial/fonts.nix.

  # Denial's GPU interaction floor, as on asama
  # (modules/devices/denial/_session/denial/access/70-nx809j-gpu-floor.rules): while the user
  # touches the screen or a shell animation runs, deniald raises the Adreno
  # 640's minimum frequency, so the first frames do not start at 257 MHz while
  # simple_ondemand catches up. deniald runs as simon, in the video group.
  services.udev.extraRules = ''
    SUBSYSTEM=="devfreq", KERNEL=="2c00000.gpu", RUN+="${pkgs.coreutils}/bin/chgrp video /sys%p/min_freq", RUN+="${pkgs.coreutils}/bin/chmod 0664 /sys%p/min_freq"
  '';
}
