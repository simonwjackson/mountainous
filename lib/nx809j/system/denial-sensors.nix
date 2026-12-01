# Denial claims orientation from Phonewave's steinerd over the system bus.
# The ADSP reads its private sensor configuration over the FastRPC channel.
{
  inputs,
  pkgs,
  nx809jFirmware,
  nx809jHexagonrpc,
  ...
}:
let
  steinerd = pkgs.callPackage ./sensors/steinerd.nix { phonewave = inputs.nx809j-phonewave; };
  sensorRoot = "${nx809jFirmware}/share/qcom/kaanapali/Nubia/NX809J";
  # There is no ADSP service to order ahead of. The ADSP must bring up its
  # GLINK channel before fastrpc probes and creates this node. Use the
  # earliest usable device event rather than waiting for multi-user.target.
  fastrpc = "dev-fastrpc\\x2dadsp\\x2dsecure.device";
in
{
  environment.systemPackages = [ steinerd ];
  services.dbus.packages = [ steinerd ];
  systemd.packages = [ steinerd ];
  systemd.services.steinerd = {
    wantedBy = [ "multi-user.target" ];
  };

  # As in the port's fedora/phonewave-nx809j service; no write access to the
  # firmware or persist and no ADSP restart on failure.
  services.udev.extraRules = ''
    ACTION=="add", KERNEL=="fastrpc-adsp-secure", TAG+="systemd", ENV{SYSTEMD_WANTS}+="nx809j-sensors-hexagonrpcd.service"
  '';
  systemd.services.nx809j-sensors-hexagonrpcd = {
    description = "RedMagic 11 Pro sensor registry for the ADSP (hexagonrpcd)";
    bindsTo = [ fastrpc ];
    after = [ fastrpc ];
    before = [ "steinerd.service" ];
    unitConfig.ConditionPathExists = "${sensorRoot}/sensors";
    serviceConfig = {
      Type = "exec";
      ExecStart = "${nx809jHexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp-secure -d adsp -s -R ${sensorRoot}";
      Restart = "always";
      RestartSec = 1;
      PrivateDevices = true;
      DevicePolicy = "closed";
      DeviceAllow = "/dev/fastrpc-adsp-secure rw";
      BindPaths = "/dev/fastrpc-adsp-secure";
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      PrivateTmp = true;
    };
  };
}
