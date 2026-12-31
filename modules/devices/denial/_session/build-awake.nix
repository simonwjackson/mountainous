{ lib, pkgs, ... }:
let
  python = pkgs.python3.withPackages (p: [ p.dbus-python p.pyudev ]);
in
{
  # The user manager is outside the login session. logind's allow_any
  # defaults require authentication for sleep and deny lid handling.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (subject.user === "simon" &&
          (action.id === "org.freedesktop.login1.inhibit-block-sleep" ||
           action.id === "org.freedesktop.login1.inhibit-handle-lid-switch"))
        return polkit.Result.YES;
    });
  '';
  systemd.user.services.build-awake = {
    description = "Hold off sleep during a build on the charger";
    wantedBy = [ "default.target" ];
    after = [ "forgerie-launch.service" ];
    unitConfig = {
      ConditionUser = "simon";
      StartLimitIntervalSec = 0;
    };
    environment.PATH = lib.mkForce "/run/current-system/sw/bin";
    serviceConfig = {
      ExecStart = "${python}/bin/python3 ${./build-awake.py}";
      Restart = "always";
      RestartSec = 3;
      TimeoutStopSec = 2;
    };
  };
}
