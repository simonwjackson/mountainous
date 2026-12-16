# NixOS for the Nubia RedMagic 11 Pro (NX809J), host asama.
#
# Brought up 2026-11-30 as `tsurugi` in korri (nix/devices/nx809j, removed
# there after 03b7365c2); moved here 2026-12-01. The hostname comes from
# modules/nixos.nix.
#
# The panel runs Denial (./denial.nix); the RNDIS + ACM USB lifeline with
# key-only SSH (./lifeline.nix); NetworkManager Wi-Fi and Tailscale
# (./network.nix); BlueZ and PipeWire. The phone's services come from the
# port's device/rootfs (Reixo0/nx809j-mainline 6a674f0): device.nix,
# audio.nix. The kernel and the boot chain are ../boot.nix; ./boot.nix here
# meets the rules its images check.
{ lib, ... }:
{
  imports = [
    ./boot.nix
    ./lifeline.nix
    ./network.nix
    ./denial.nix
    ./denial-settings.nix
    ./denial-access.nix
    ./denial-sleep.nix
    ./denial-sensors.nix
    ./denial-camera.nix
    ./denial-controls.nix
    ./keyboard.nix
    ./denial-privacy.nix
    ./gnss.nix
    ./denial-tuning.nix
    ./device.nix
    ./audio.nix
    ./audio-policy.nix
    ./modem.nix
    ./fleet-ssh.nix
    ./video.nix
    ./haptics.nix
    ./tablet-monitor.nix
    ./droidloom.nix
    ./npu.nix
  ];

  # Android apps as Denial windows (./droidloom.nix). Google apps were on
  # before Android first started (2026-12-14); turning them off or on now
  # needs Android's storage moved away (docs/asama.md, "Droidloom").
  mountainous.nx809j.droidloom = {
    enable = true;
    gapps = true;
  };

  # Denial's settings as declared defaults; the phone keeps only its own
  # changes over them (./denial-settings.nix, docs/asama.md, "Settings").
  mountainous.nx809j.denial.settingsDefaults = ./denial/settings-defaults.json;

  # Simon's Galaxy Tab S11 Ultra as a wired monitor (./tablet-monitor.nix).
  # Moreland leases HEADLESS-1 from Denial for each stream (an extended
  # desktop with the tablet's touch and pen); it exists only while the
  # tablet streams.
  mountainous.nx809j.tabletMonitor = {
    enable = true;
    virtualOutput = "2960x1848@120";
  };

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
