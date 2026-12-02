# Myoko's desktop on asama: Hyprland with the Quickshell bars, from the
# `desktop` layer (modules/hyprland.nix), as a second session beside
# Denial. Imported by modules/hosts/asama.nix, which adds the layers.
#
# Denial stays the default. tty1 autologins simon and the login shell starts
# Denial (./denial.nix). `asama-session hyprland` (or "Hyprland desktop" in
# Denial's launcher) leaves a one-shot request and ends the tty1 session;
# the next autologin starts Hyprland through the layer's start-mountainous.
# Super+Shift+E (the layer's exit), `asama-session denial`, a Hyprland crash
# or a reboot all return to Denial: nothing persists the choice.
#
# Why not greetd, the layer's own login: it would take tty1 from Denial's
# autologin and put a text greeter on a touch panel.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = config.services.getty.autologinUser;

  # The desktop layer binds its shell services to graphical-session.target,
  # and Denial's denial-session.target binds that target too: in Denial they
  # would start a second notification daemon, bars, idle lock and pairing
  # agent. They follow hyprland-session.target instead, like the layer's
  # desktop-theme, and stop with it (hypridle has no PartOf of its own and
  # would outlive Hyprland). checks.asama-sessions (modules/asama-sessions-check.nix)
  # fails when the layer adds a unit that this list does not place.
  hyprlandOnly = [
    "bluetooth-pairing-agent"
    "hypridle"
    "mountainous-brightness"
    "notifyd"
    "pyxamp"
    "pyxamp-daemon"
    "quickshell"
  ];

  asamaSession = pkgs.writeShellApplication {
    name = "asama-session";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.procps
      pkgs.systemd
      pkgs.util-linux
      config.programs.hyprland.package
    ];
    text = builtins.replaceStrings [ "@user@" ] [ user ] (builtins.readFile ./hyprland-session.sh);
  };

  # Both launchers list both entries. OnlyShowIn would need registered
  # desktop names (desktop-file-validate refuses "Denial" and "Hyprland");
  # the entry for the session already running only says so.
  toHyprland = pkgs.makeDesktopItem {
    name = "asama-session-hyprland";
    desktopName = "Hyprland desktop";
    comment = "Close Denial and start Myoko's desktop";
    exec = "asama-session hyprland";
    icon = "preferences-desktop-display";
    categories = [ "System" ];
  };
  toDenial = pkgs.makeDesktopItem {
    name = "asama-session-denial";
    desktopName = "Denial";
    comment = "Close Hyprland and return to Denial";
    exec = "asama-session denial";
    icon = "phone";
    categories = [ "System" ];
  };
in
{
  services.greetd.enable = false;

  # The layer's fixed speaker ranking replaces WirePlumber's stored default
  # in both sessions; the phone's default is its media role loopback
  # (./audio.nix), which the ranking does not know.
  mountainous.audio.ranking.enable = false;

  # The power key. Denial handles it itself and holds logind's
  # handle-power-key block inhibitor while it runs, so this setting acts
  # only when Denial does not: under Hyprland a short press locks the
  # session (hypridle runs hyprlock; the panel blanks 30 s later, the
  # layer's lock policy). With ./denial.nix's "ignore" it did nothing, and
  # a long press, still poweroff, was the only way out (2026-12-02).
  services.logind.settings.Login.HandlePowerKey = lib.mkForce "lock";

  # TODO(asama, cable-in reboot): Plymouth (desktop-shared) changes the
  # initrd, so it waits for a reboot with the USB lifeline attached
  # (docs/asama.md, Deploy). Until then this system's initrd is the one
  # Denial alone booted with.
  boot.plymouth.enable = false;

  systemd.user.services = lib.genAttrs hyprlandOnly (_: {
    wantedBy = lib.mkForce [ "hyprland-session.target" ];
    partOf = [ "hyprland-session.target" ];
  });

  # Denial's portal backend restarts on failure. When logind ends Denial's
  # session it loses Denial's IPC, fails, and restarted every 3 s under
  # Hyprland (seen 2026-12-02). It serves only Denial. A plain drop-in:
  # systemd.user.services would also replace the upstream unit's PATH.
  systemd.packages = [
    (pkgs.writeTextDir "lib/systemd/user/denial-portal.service.d/10-denial-only.conf" ''
      [Unit]
      ConditionEnvironment=XDG_CURRENT_DESKTOP=Denial
    '')
  ];

  # The panel's fixed place in Hyprland (./hyprland-outputs.lua).
  hjem.users.${user}.files.".config/hypr/host-outputs.lua".source = ./hyprland-outputs.lua;

  environment.systemPackages = [
    asamaSession
    toHyprland
    toDenial
  ];

  # Before ./denial.nix's block, which execs Denial.
  environment.loginShellInit = lib.mkBefore ''
    if [ "$(tty)" = /dev/tty1 ] && [ "$USER" = ${user} ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      # A fresh tty1 login: any graphical session still active belongs to the
      # session that just ended (Denial or Hyprland ended by logind). Stop it,
      # so its units do not run on in the next one.
      systemctl --user stop graphical-session.target 2>/dev/null || true
      request="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/mountainous-next-session"
      if [ "$(cat "$request" 2>/dev/null)" = hyprland ]; then
        rm -f "$request"
        # As Denial does: msm's render node exists once the display pipe and
        # the GPU have bound.
        for _ in $(seq 1 300); do [ -e /dev/dri/renderD128 ] && break; sleep 0.1; done
        exec ${config.system.build.startMountainous}/bin/start-mountainous
      fi
    fi
  '';
}
