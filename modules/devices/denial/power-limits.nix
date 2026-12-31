{ ... }:
let
  python = pkgs: pkgs.python3.withPackages (p: [ p.dbus-python p.pygobject3 ]);
  name = "org.mountainous.Power1";
in
{
  nixos.modules.power-limits = { pkgs, ... }:
    let
      command = "${python pkgs}/bin/python3 -E -s ${./_power}/service.py";
      policy = pkgs.writeTextDir "share/dbus-1/system.d/${name}.conf" ''
        <busconfig>
          <policy context="default">
            <deny own="${name}"/>
            <deny send_destination="${name}"/>
          </policy>
          <policy user="root">
            <allow own="${name}"/>
            <allow send_destination="${name}"/>
          </policy>
          <policy user="simon">
            <allow send_destination="${name}" send_interface="${name}"/>
            <allow send_destination="${name}" send_interface="org.freedesktop.DBus.Introspectable"/>
          </policy>
        </busconfig>
      '';
    in
    {
      mountainous.denialDevice.powerTile = true;
      services.dbus.packages = [ policy ];
      systemd.services.power-limits = {
        description = "Manual CPU and GPU ceilings";
        wantedBy = [ "multi-user.target" ];
        onFailure = [ "power-limits-recover.service" ];
        serviceConfig = {
          Type = "dbus";
          BusName = name;
          ExecStart = command;
          ExecStopPost = "${command} --restore";
          Restart = "on-failure";
          RuntimeDirectory = "power-limits";
          RuntimeDirectoryMode = "0700";
          RuntimeDirectoryPreserve = "yes";
          CapabilityBoundingSet = "";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateDevices = true;
          RestrictAddressFamilies = [ "AF_UNIX" ];
        };
      };
      # ExecStopPost cannot undo a hidden request. Preserve the boot-local
      # journal after systemd cleans up the stopped unit and retry separately.
      systemd.services.power-limits-recover = {
        description = "Finish restoring unmasked Power ceilings";
        unitConfig.ConditionPathExists = "/run/power-limits/restore.json";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${command} --recover";
          Restart = "on-failure";
          RestartSec = "10s";
          CapabilityBoundingSet = "";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ReadWritePaths = [ "/run/power-limits" ];
          ProtectHome = true;
          PrivateDevices = true;
          RestrictAddressFamilies = [ "AF_UNIX" ];
        };
      };
    };

  perSystem = { pkgs, ... }: {
    checks.power-limits = pkgs.runCommand "power-limits-test" {
      nativeBuildInputs = [ (python pkgs) pkgs.dbus ];
    } ''
      cd ${./_power}
      dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf -- python3 -B test_limits.py
      touch "$out"
    '';
  };
}
