# What goes on the NX809J's `esp` partition, apart from the system itself:
#
#   mu          Mu-Silicium for the NX809J: Mu-nx809j.img and MU.fd
#               (./mu-silicium.nix, with the phone's uefi_a and our DTB)
#   dispatch    BOOTAA64.EFI, the ESP dispatcher (./dispatch.nix)
#   stage       nx809j-esp-stage: writes the ESP tree for a NixOS system
#   bootDefault pkgs -> nx809j-boot-default: switch Canoe's default between
#               Linux and Android from Linux (writes canoe.cfg on the ESP only)
{
  pkgs,
  sources,
  inputs,
  dtb,
  canoeRoot,
}:
let
  muSource = pkgs.callPackage ./mu-silicium-source.nix { };
  mu = pkgs.callPackage ./mu-silicium.nix {
    inherit sources muSource dtb;
    uefiImg = inputs.uefi_a;
  };
  dispatch = pkgs.callPackage ./dispatch.nix { inherit sources; };

  # systemdBoot: systemd-bootaa64.efi of the system the ESP boots.
  stage =
    systemdBoot: dtbName: host:
    pkgs.writeShellApplication {
      name = "nx809j-esp-stage";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.gnused
      ];
      text = ''
        export NX809J_DISPATCH=${dispatch}/BOOTAA64.EFI
        export NX809J_MU_FD=${mu}/MU.fd
        export NX809J_CANOE_ROOT=${canoeRoot}
        export NX809J_SYSTEMD_BOOT=${systemdBoot}
        export NX809J_DTB=${dtbName}.dtb
        export NX809J_HOST=${host}
        ${builtins.readFile ./nx809j-esp-stage.sh}
      '';
    };

  # A function of the package set: the phone's system adds
  # `bootDefault pkgs` (aarch64) to its packages.
  bootDefault =
    p:
    p.writeShellApplication {
      name = "nx809j-boot-default";
      runtimeInputs = [
        p.coreutils
        p.gnused
        p.gnugrep
      ];
      text = builtins.readFile ./nx809j-boot-default.sh;
    };
in
{
  inherit
    muSource
    mu
    dispatch
    stage
    bootDefault
    ;
}
