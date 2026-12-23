# NixOS for the Nubia RedMagic 11 Pro (NX809J), host asama.
#
# Brought up 2026-11-30 as `tsurugi` in korri (nix/devices/nx809j, removed
# there after 03b7365c2); moved here 2026-12-01. The hostname comes from
# modules/nixos.nix.
#
# The phone's hardware support is nixos-nx809j (github:simonwjackson/nixos-nx809j,
# hardware.nx809j, enabled in modules/devices/asama/nx809j.nix): kernel, boot chain,
# firmware, audio, modem, sensors, sleep. Here is what is Simon's: Denial
# (./denial.nix), the lifeline's SSH (./lifeline.nix), Tailscale and the
# carrier (./network.nix, ./modem.nix), Droidloom, the tablet monitor.
{ lib, pkgs, ... }:
{
  imports = [
    ./lifeline.nix
    ./network.nix
    ./denial.nix
    ../../denial/_session/denial-settings.nix
    ./denial-access.nix
    ./denial-sleep.nix
    ./denial-camera.nix
    ./denial-controls.nix
    ./keyboard.nix
    ./denial-privacy.nix
    ./audio.nix
    ./audio-policy.nix
    ./modem.nix
    ./mobile-data.nix
    ./data-usage.nix
    ./fleet-ssh.nix
    ./tablet-monitor.nix
    ./droidloom.nix
  ];

  # Android apps as Denial windows (./droidloom.nix). Google apps were on
  # before Android first started (2026-12-14); turning them off or on now
  # needs Android's storage moved away (docs/asama.md, "Droidloom").
  mountainous.nx809j.droidloom = {
    enable = true;
    gapps = true;
  };

  # Denial's settings as declared defaults; the phone keeps only its own
  # changes over them (../../denial/_session/denial-settings.nix, docs/asama.md, "Settings").
  mountainous.nx809j.denial.settingsDefaults = ../../denial/_session/denial/settings-defaults.json;

  # Simon's Galaxy Tab S11 Ultra as a wired monitor (./tablet-monitor.nix).
  # Moreland leases HEADLESS-1 from Denial for each stream (an extended
  # desktop with the tablet's touch and pen); it exists only while the
  # tablet streams.
  mountainous.nx809j.tabletMonitor = {
    enable = true;
    virtualOutput = "2960x1848@120";
  };

  environment.systemPackages = with pkgs; [
    usbutils
    pciutils
    htop
    git
    e2fsprogs
    rsync
  ];

  # The port's entry prints at loglevel 4 (nixos-nx809j sets it as a
  # default); bootvine's default of 3 (modules/desktop/boot/boot-screen.nix) does not
  # apply to the phone, as before the move.
  boot.consoleLogLevel = 4;

  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "root" ];
    # The phone does not build (owner, 2026-12-14; docs/decisions/asama-heat.md
    # decision 3). Every derivation goes to fuji and yari, its builders.
    max-jobs = 0;
  };
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };

  documentation.enable = false;
  documentation.nixos.enable = false;
  services.xserver.enable = false;
  environment.defaultPackages = lib.mkForce [ ];
  nixpkgs.flake.setNixPath = false;
  nixpkgs.flake.setFlakeRegistry = false;

  services.speechd.enable = lib.mkForce false;

  system.stateVersion = "26.11";
}
