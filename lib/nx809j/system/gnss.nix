# Qualcomm LOC -> NMEA for GeoClue only. ModemManager keeps mobile data;
# do not enable its GPS sources alongside this bridge on the shared modem.
{
  nx809jBoot,
  pkgs,
  ...
}:
let
  socket = "/run/nx809j-gnss/nmea.sock";
  daemon = pkgs.runCommand "nx809j-gnss" { } ''
    install -Dm755 ${nx809jBoot.sources.port}/device/rootfs/usr/libexec/nx809j-gnss \
      "$out/libexec/nx809j-gnss"
    cd "$out/libexec"
    patch -p1 < ${./gnss/session-log.patch}
    ${pkgs.python3}/bin/python3 -m py_compile nx809j-gnss
    rm -r __pycache__
  '';
  # Keep the stock D-Bus registration and change only the service executable.
  # A configured Unix socket must suppress LAN discovery.
  geoclue = pkgs.geoclue2.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/gclue-nmea-source.c --replace-fail \
        '        if (priv->avahi_client) {' \
        '        if (gclue_config_get_nmea_socket (gclue_config_get_singleton ()) != NULL)
                      return;

              if (priv->avahi_client) {'
    '';
  });
in
{
  services.geoclue2.enableNmea = true;
  environment.etc."geoclue/conf.d/90-nx809j-gnss.conf".text = ''
    [network-nmea]
    nmea-socket=${socket}

    [ip]
    enable=false
  '';

  systemd.services.nx809j-gnss = {
    description = "NX809J modem GNSS for GeoClue";
    after = [ "rmtfs.service" ];
    serviceConfig = {
      Type = "notify";
      ExecStart = "${pkgs.python3}/bin/python3 ${daemon}/libexec/nx809j-gnss";
      Restart = "on-failure";
      RestartSec = 5;
      RuntimeDirectory = "nx809j-gnss";
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = [ "AF_UNIX" "AF_QIPCRTR" ];
    };
  };
  systemd.services.geoclue = {
    serviceConfig.ExecStart = [
      ""
      "${geoclue}/libexec/geoclue"
    ];
    wants = [ "nx809j-gnss.service" ];
    after = [ "nx809j-gnss.service" ];
  };
}
