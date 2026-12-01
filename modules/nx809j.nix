# The Nubia RedMagic 11 Pro (NX809J, SM8850): the `nx809j` layer and the
# boot chain's build outputs. Host asama (modules/hosts/asama.nix).
#
# The NixOS system is lib/nx809j/system; the boot chain (kernel, Canoe,
# Mu-Silicium, ESP and root images, the LUN 0 GPT tool) is
# lib/nx809j/boot.nix. docs/asama.md describes the phone and its recovery.
#
# The phone's own files (firmware, uefi_a, ABL, vbmeta, gpt.txt) enter the
# store by hash (requireFile) on the build host. They are unfree, and the
# firmware rides in the system closure: no derivation here, and no closure
# of asama, may go to a binary cache (the nix-extras CI builds only the
# attributes it lists; none of these).
{
  inputs,
  config,
  lib,
  ...
}:
let
  nixpkgs = inputs.korri.inputs.nixpkgs;
  hostSystem = "x86_64-linux";

  # The firmware tarball is local to the build host; its derivation is unfree.
  firmwarePkgs = import nixpkgs {
    system = hostSystem;
    config.allowUnfreePredicate =
      pkg:
      builtins.elem (pkg.name or "") [
        "nx809j-device-firmware"
        "nx809j-firmware.tar.gz"
      ];
  };
  firmware = firmwarePkgs.callPackage ../lib/nx809j/firmware { };

  boot =
    consoleConfiguration:
    import ../lib/nx809j/boot.nix {
      inherit nixpkgs consoleConfiguration;
      flakeInputs = inputs;
    };
  # The system only reads the kernel and the ESP helpers; the images read
  # the system.
  systemBoot = boot null;
  imageBoot = boot config.flake.nixosConfigurations.asama;
in
{
  nixos.modules.nx809j = {
    _module.args = {
      nx809jBoot = systemBoot;
      nx809jFirmware = firmware;
    };
    imports = [ ../lib/nx809j/system/configuration.nix ];
  };

  perSystem =
    { system, ... }:
    lib.optionalAttrs (system == hostSystem) {
      packages = imageBoot.packages // {
        # The phone's own firmware (requireFile; lib/nx809j/system/README.md).
        nx809j-firmware = firmware;
        nx809j-firmware-tarball = firmwarePkgs.writeShellApplication {
          name = "nx809j-firmware-tarball";
          runtimeInputs = with firmwarePkgs; [
            gnutar
            gzip
            coreutils
            findutils
            e2fsprogs
            gawk
          ];
          text = builtins.readFile ../lib/nx809j/firmware/make-tarball.sh;
        };
      };
      checks = imageBoot.checks;
    };
}
