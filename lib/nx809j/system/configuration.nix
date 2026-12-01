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
    ./denial-access.nix
    ./denial-sleep.nix
    ./denial-sensors.nix
    ./denial-controls.nix
    ./keyboard.nix
    ./denial-privacy.nix
    ./denial-tuning.nix
    ./device.nix
    ./audio.nix
    ./modem.nix
  ];

  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "root" ];
    # The phone does not compile by default: builds run on fuji (driven from
    # zao) and closures are copied here (owner, 2026-12-01, after on-phone
    # compiles held the CPU at 102 °C and the charging battery at 50 °C).
    # A one-off `--option max-jobs auto` still works for root.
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
