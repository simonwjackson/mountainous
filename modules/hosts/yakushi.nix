# Mac mini (2018, Macmini8,1). Hiyori boots from the separate PNY recovery USB.
{ self, lib, ... }:
{
  fleet.hostKeys.yakushi = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEqqKXqAE7qeLIPu9WVtj3ddZrWDbsw8pZhKdBffpH+b";

  nixos.hosts.yakushi = {
    layers = [
      "disk"
      "server"
      "launch"
      "launch-behind-services"
      "store-room"
      # A second copy at home of the password vault's encrypted backups.
      "vault-pull"
    ];

    module = {
      # For the day it becomes a fleet builder: its secret half is in place.
      #   resultsKey = "yakushi-results-1:4+V4meoGnB/eXghCWXHf0xdqBhdsmrClxH1aHesSu6w=";
      mountainous.launch.builds = true;
      # What it is there for: builds, by the launcher and by Nix.
      mountainous.switch.units = [
        "launch-cap.service"
        "nix-daemon.socket"
        "simon:forgerie-launch.service"
      ];
      # 112 GiB of disk. The weekly clean-up took generations of 14 days too.
      mountainous.storeRoom.oldGenerations = "14d";

      # Apple's ANS2 controller exposes this 4K-sector SSD through the stock nvme driver.
      mountainous.disk.device = "/dev/disk/by-id/nvme-APPLE_SSD_AP0128M_C07847401KEKXPGAT";
    };
  };

  perSystem =
    { pkgs, system, ... }:
    lib.mkIf (system == "x86_64-linux") {
      checks.yakushi-install =
        let
          c = self.nixosConfigurations.yakushi.config;
          disks = c.disko.devices.disk;
        in
        assert builtins.attrNames disks == [ "yakushi" ];
        assert disks.yakushi.device == "/dev/disk/by-id/nvme-APPLE_SSD_AP0128M_C07847401KEKXPGAT";
        assert c.fileSystems."/".device == "/dev/disk/by-partlabel/disk-yakushi-root";
        assert c.fileSystems."/boot".device == "/dev/disk/by-partlabel/disk-yakushi-ESP";
        assert
          c.boot.loader.systemd-boot.enable && builtins.elem "nvme" c.boot.initrd.availableKernelModules;
        pkgs.runCommand "yakushi-install" { } "touch $out";
    };
}
