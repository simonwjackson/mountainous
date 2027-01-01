# Charging stops by battery temperature without a new kernel: a device tree
# overlay that makes the thermistors readable, and tabs6-charged in place of
# Korri's loop, which raised the limits and looked at no temperature.
# The kernel driver replaces all of this.
{ lib, pkgs, ... }:
let
  charged = pkgs.runCommandCC "tabs6-charged" { meta.mainProgram = "tabs6-charged"; } ''
    mkdir -p $out/bin
    $CC -std=gnu11 -Wall -Wextra -Werror -O2 -I${./.} ${./tabs6-charged.c} -o $out/bin/tabs6-charged
  '';
in
{
  hardware.deviceTree.overlays = [
    {
      name = "thermistors";
      dtsFile = ./thermistors.dts;
    }
  ];
  systemd.services.tabs6-charge = {
    description = lib.mkForce "Tab S6 charging by battery temperature (SM5705)";
    environment = lib.mkForce { };
    serviceConfig = {
      # Without a number of cycles the battery counts as an old one: 4.24 V.
      ExecStart = lib.mkForce "${charged}/bin/tabs6-charged";
      # Nobody watches the battery until it runs again.
      ExecStopPost = "${charged}/bin/tabs6-charged --safe";
    };
  };
}
