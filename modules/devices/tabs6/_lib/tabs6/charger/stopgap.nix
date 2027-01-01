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
      # At most 4.35 V, by the count of cycles (battery-cycles.h).
      # At most 2 A, and 3 A only from a source that offers them at 5 V.
      ExecStart = lib.mkForce "${charged}/bin/tabs6-charged";
      # Nobody watches the battery until it runs again.
      ExecStopPost = "${charged}/bin/tabs6-charged --safe";
      # It reports after each whole round, every 10 s. A program that hangs is
      # killed, and then ExecStopPost runs. A round makes at most about 30
      # transfers, and above 2 A a look each second makes 8 more. The I2C
      # controller gives up on one after 1 s, and the first one that fails ends
      # the look or the round.
      WatchdogSec = 60;
      WatchdogSignal = "SIGKILL";
      NotifyAccess = "main";
      # What went into the battery, for its age.
      StateDirectory = "tabs6-charge";
      # For ExecStopPost too: it must not hang either.
      TimeoutStopSec = 20;
    };
  };
}
