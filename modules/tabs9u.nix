{ config, inputs, lib, ... }:
let
  host = config.flake.nixosConfigurations.tabs9u.config;
in {
  nixos.modules.tabs9u = { pkgs, ... }: {
    imports = [ ../lib/tabs6/configuration.nix ];
    boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor (import ../lib/tabs9u/kernel.nix { inherit pkgs inputs; }));
    boot.initrd.enable = false;
    boot.loader.grub.enable = false;
    fileSystems."/" = { device = "/dev/disk/by-partlabel/linuxroot"; fsType = "ext4"; };
  };
  perSystem = { system, ... }: lib.optionalAttrs (system == "x86_64-linux") {
    packages.tabs9u-kernel = host.boot.kernelPackages.kernel;
  };
}
