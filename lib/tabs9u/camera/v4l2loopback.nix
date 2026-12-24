# v4l2loopback for the running kernel (../kernel-module.nix).
{ lib, pkgs, kernel }:
let
  inherit (pkgs.linuxPackages.v4l2loopback) src version;
in
import ../kernel-module.nix {
  inherit lib kernel version;
  name = "v4l2loopback";
  folder = "loopback";
  prepare = lib.removeSuffix "\n" ''
    cp ${src}/v4l2loopback.c ${src}/v4l2loopback.h ${src}/v4l2loopback_formats.h loopback/
    echo 'obj-m := v4l2loopback.o' > loopback/Kbuild
  '';
  uses = "videodev";
  install = ''
    install -Dm644 ${src}/COPYING -t "$out/share/licenses/v4l2loopback"
  '';
}
