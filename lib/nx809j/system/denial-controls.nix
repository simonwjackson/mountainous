# The game-mode slider, the two shoulder inputs combined into a gamepad,
# and the RGB lights/torch. The two Python scripts are byte-identical.
{ pkgs, ... }:
let
  python = pkgs.python3.withPackages (p: [ p.evdev ]);
  rules = pkgs.runCommand "nx809j-denial-controls-rules" { } ''
    install -Dm644 ${./denial/controls/70-nx809j-triggers.rules} \
      $out/lib/udev/rules.d/70-nx809j-triggers.rules
    sed -e 's|/bin/sh|${pkgs.runtimeShell}|g' \
        -e 's|chgrp |${pkgs.coreutils}/bin/chgrp |g' \
        -e 's|chmod |${pkgs.coreutils}/bin/chmod |g' \
      ${./denial/controls/70-nx809j-leds.rules} > $out/lib/udev/rules.d/70-nx809j-leds.rules
  '';
in
{
  services.udev.packages = [ rules ];
  # Stage 2 only. The pattern trigger is not loaded on demand.
  environment.etc."modules-load.d/nx809j-leds.conf".source = ./denial/controls/nx809j-leds.conf;

  # The right trigger's udev event requests this unit. Do not expose uinput
  # to the session user or start the aggregator before its inputs appear.
  systemd.services.nx809j-triggers = {
    description = "Shoulder triggers as a gamepad";
    serviceConfig = {
      ExecStartPre = "-${pkgs.kmod}/bin/modprobe uinput";
      ExecStart = "${python}/bin/python3 ${./denial/controls/nx809j-triggers}";
      Restart = "on-failure";
      RestartSec = 2;
    };
  };
  systemd.user.services.nx809j-slider = {
    description = "Game mode slider actions";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    unitConfig.ConditionUser = "simon";
    serviceConfig = {
      ExecStart = "${python}/bin/python3 ${./denial/controls/nx809j-slider}";
      Restart = "on-failure";
      RestartSec = 2;
    };
  };
}
