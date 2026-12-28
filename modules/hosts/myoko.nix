# Samsung Galaxy Book3 Pro 360 NP960QFG-KA1US, installed on its internal NVMe.
# The removable Hiyori USB is a separate host and must not be partitioned here.
let
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDnwTRGEJE12P1y2kEHjZzDIz7Ky+Hr+tSJOAclU7vR9";
in
{
  # Myoko builds for the fleet only at home on mains power, unless Simon
  # chooses otherwise from the bar (nix-builder-gate).
  fleet.builders.myoko = {
    cpus = 16;
    speedFactor = 1;
    # Simon's desktop comes first: two builds in at most half of its 15 GB.
    # Four builds used up the memory on 2026-12-24.
    maxJobs = 2;
    memoryHigh = "40%";
    memoryMax = "50%";
    gate = "home";
    resultsKey = "myoko-results-1:LYD5DB1sUWguZxRE+xyBG3l516+LHBRQJLIEPQ7EqGk=";
    inherit hostKey;
  };
  fleet.hostKeys.myoko = hostKey;

  nixos.hosts.myoko = {
    system = "x86_64-linux";
    layers = [
      "galaxy-book3-camera"
      "desktop"
      "launch"
      "launch-behind-desktop"
      # Its Nix store has no weekly clean-up: it gives way by need.
      "store-room"
      "desktop-shared"
      # Simon's keyboard remap (modules/desktop/kanata/kanata.nix).
      "kanata"
      "disk"
      "encrypted-root"
      # Hensou Files: its service, the folder handler, the udisks2 rule
      # (modules/desktop/apps/hensou-files.nix).
      "files"
      "galaxy-book3"
      # Opensky, desktop control by text or voice through the AI gateway
      # (modules/desktop/opensky/opensky.nix).
      "opensky"
      "session-restore"
      # Flatpak with Flathub (modules/desktop/apps/flatpak.nix). The forgerie-rs app comes
      # from its own user remote, so it updates without a NixOS deploy.
      "flatpak"
      # `forgerie-watch`: watches an update of Forgerie on Fuji from outside, and calls `pi` only when something has to be done.
      "forgerie-watch"
    ];

    module =
      { pkgs, ... }:
      {
        mountainous.launch.builds = true;
        # Simon sits at it: no way back may restart it (docs/design/fleet-role.md).
        mountainous.switch.mayRestart = false;

        # Track the newest kernel in the locked nixpkgs revision on Myoko.
        # Keep Hiyori's recovery USB on the default kernel.
        boot.kernelPackages = pkgs.linuxPackages_latest;

        # Verified on the Samsung: WDSN740-SDDPNQD-1T00-1004,
        # serial 22501B805583, 1024209543168 bytes, /dev/nvme0n1.
        mountainous.disk.device = "/dev/disk/by-id/nvme-WDSN740-SDDPNQD-1T00-1004_22501B805583";

        # Off with the meetings app on Rakku (2026-12-28). Downloaded transcripts
        # stay where they are; true sends them once the app is back.
        mountainous.features.meetings-upload.enable = false;

        # The Android tablet as a second screen below the panel, over Tailscale.
        mountainous.features.sunshine.enable = true;

        # OBS's program output as a camera in Chromium video calls.
        mountainous.features.obs.enable = true;

        # The operator's daily machine shows the servers' storage health.
        mountainous.features.storage-health.enable = true;

        # Every Chromium page in its own window (Tab-less, vertical tabs
        # collapsed). See docs/plans/desktop-themes/tabless.md for the cost.
        mountainous.browser.tabless.enable = true;
      };
  };
}
