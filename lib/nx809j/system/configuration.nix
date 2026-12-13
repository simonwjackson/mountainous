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
    ./denial-camera.nix
    ./denial-controls.nix
    ./keyboard.nix
    ./denial-privacy.nix
    ./gnss.nix
    ./denial-tuning.nix
    ./device.nix
    ./audio.nix
    ./modem.nix
    ./fleet-ssh.nix
    ./video.nix
    ./haptics.nix
    ./tablet-monitor.nix
  ];

  # Simon's Galaxy Tab S11 Ultra as a wired monitor (./tablet-monitor.nix).
  # It mirrors DSI-1 for now: Denial 0.7.1 runs as upstream's release
  # binaries (owner, 2026-12-13, speed first), and the leased HEADLESS-1
  # output (virtualOutput = "2960x1848@120") needs the compositor patches
  # and the abnuo/nutus forks rebuilt on 0.7.1. Set it again when they are.
  mountainous.nx809j.tabletMonitor = {
    enable = true;
    virtualOutput = null;
  };

  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "root" ];
    # The phone builds its own packages (owner, 2026-12-13), beside fuji
    # and yari. Two cores a job keeps eight parallel jobs near the CPU count
    # while the dock heat test is pending (docs/decisions/asama-heat.md).
    max-jobs = "auto";
    cores = 2;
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
