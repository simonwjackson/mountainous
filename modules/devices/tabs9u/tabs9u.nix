{ config, lib, inputs, ... }:
let
  # The one host with this hardware, on linux-perpetua as it runs, and the same
  # system on the kernel of the Ubuntu port.
  daisen = config.flake.nixosConfigurations.daisen;
  host = (daisen.extendModules {
    modules = [ { mountainous.tabs9u.kernel = lib.mkForce "port"; } ];
  }).config;
  images = host.system.build.tabs9uImages;
  perpetua = daisen.config;
  checkImages = pkgs: images: pkgs.runCommand "check-tabs9u-images" { } ''
    say() { echo "$*" >&2; }
    . ${./_lib/tabs9u/boot-set.sh}
    check_set ${images}
    touch "$out"
  '';
  inherit (config.nixos.hosts.daisen) enrolled;
in {
  nixos.modules.tabs9u = { imports = [ ./_lib/tabs9u/board.nix ]; };
  perSystem = { system, pkgs, ... }: let
    # Installs both systems. Perpetua starts, and 7.2.9 is the generation before.
    perpetuaInstaller = (import ./_lib/tabs9u/installer.nix {
      inherit pkgs enrolled;
      host = perpetua;
      images = perpetua.system.build.tabs9uImages;
      previous = host;
    }).packages;
  in lib.optionalAttrs (system == "x86_64-linux") {
    packages = (import ./_lib/tabs9u/installer.nix { inherit pkgs host images enrolled; }).packages // {
      tabs9u-kernel = host.boot.kernelPackages.kernel;
      tabs9u-images = images;
      tabs9u-perpetua-kernel = perpetua.boot.kernelPackages.kernel;
      tabs9u-perpetua-images = perpetua.system.build.tabs9uImages;
      tabs9u-perpetua-system = perpetua.system.build.toplevel;
      tabs9u-perpetua-sets = import ./_lib/tabs9u/perpetua/sets.nix { inherit pkgs perpetua; };
      tabs9u-perpetua-rootfs = perpetuaInstaller.tabs9u-rootfs;
      tabs9u-perpetua-installer = perpetuaInstaller.tabs9u-installer;
    };
    # Only the image and kernel-needs checks use a kernel. The others take
    # minutes.
    checks = import ./_lib/tabs9u/tests.nix { inherit pkgs inputs; } // {
      # Complete only on tabs9u-final: five secrets come with the enrolment.
      daisen-secret-keys = import ./_lib/secret-keys-check.nix {
        inherit pkgs;
        name = "daisen";
        secrets = host.sops.secrets;
      };
      tabs9u-kernel-needs = import ./_lib/kernel-needs-check.nix {
        inherit pkgs;
        name = "tabs9u";
        system = host;
      };
      tabs9u-perpetua-kernel-needs = import ./_lib/kernel-needs-check.nix {
        inherit pkgs;
        name = "tabs9u-perpetua";
        system = perpetua;
      };
      tabs9u-images = checkImages pkgs images;
      tabs9u-perpetua-images = checkImages pkgs perpetua.system.build.tabs9uImages;
    };
  };
}
