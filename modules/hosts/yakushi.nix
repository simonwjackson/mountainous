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
    ];

    module = {
      mountainous.launch.builds = true;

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
