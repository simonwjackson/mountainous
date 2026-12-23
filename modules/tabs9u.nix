{ config, lib, inputs, ... }:
let
  # The one host with this hardware.
  host = config.flake.nixosConfigurations.daisen.config;
  images = host.system.build.tabs9uImages;
in {
  nixos.modules.tabs9u = { imports = [ ../lib/tabs9u/board.nix ]; };
  perSystem = { system, pkgs, ... }: lib.optionalAttrs (system == "x86_64-linux") {
    packages = (import ../lib/tabs9u/installer.nix {
      inherit pkgs host images;
      inherit (config.nixos.hosts.daisen) enrolled;
    }).packages // {
      tabs9u-kernel = host.boot.kernelPackages.kernel;
      tabs9u-images = images;
      # nix run .#tabs9u-test-zip -- TWRP-gts9u-V2.img INSTALLER.zip
      tabs9u-test-zip = pkgs.writeShellApplication {
        name = "tabs9u-test-zip";
        runtimeInputs = with pkgs; [ cpio python3 qemu-user ];
        text = ''exec python3 ${../lib/tabs9u/tests/twrp-memory.py} "$@"'';
      };
    };
    # Only tabs9u-images and tabs9u-kernel-needs use the kernel. The others take
    # minutes.
    checks = import ../lib/tabs9u/tests.nix { inherit pkgs inputs; } // {
      # Complete only on tabs9u-final: five secrets come with the enrolment.
      daisen-secret-keys = import ../lib/secret-keys-check.nix {
        inherit pkgs;
        name = "daisen";
        secrets = host.sops.secrets;
      };
      tabs9u-kernel-needs = import ../lib/kernel-needs-check.nix {
        inherit pkgs;
        name = "tabs9u";
        system = host;
      };
      tabs9u-images = pkgs.runCommand "check-tabs9u-images" { } ''
        say() { echo "$*" >&2; }
        . ${../lib/tabs9u/boot-set.sh}
        check_set ${images}
        touch "$out"
      '';
    };
  };
}
