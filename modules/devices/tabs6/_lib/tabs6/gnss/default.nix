# GPS for GeoClue from the GNSS engine in the modem's firmware (QMI LOC over QRTR),
# which also runs Wi-Fi. Off by default; docs/operations/rokko-gps.md has the first
# try by hand.
#
# A session is open only while an app asks GeoClue for an exact position. Nothing here
# starts, stops or restarts the modem, or sets its operating mode.
{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.mountainous.tabs6.gnss;
  state = "/var/lib/tabs6-gnss";
in
{
  options.mountainous.tabs6.gnss = {
    enable = lib.mkEnableOption "GPS for GeoClue from the modem of the Tab S6";
    xtra.enable = lib.mkEnableOption ''
      predicted orbits for a faster first fix. While an app asks for a position, at most
      once a day, this fetches a file from path1, path2 or path3.xtracloud.net, which are
      Qualcomm's: they see the tablet's public IP address and when it looks for a position.
      The position itself is not sent'';
    package = lib.mkOption {
      type = lib.types.package;
      internal = true;
      default = (import ../../../../denial/_session/denial/cross.nix { inherit pkgs inputs; }).call ./package.nix {
        phonewave = inputs.nx809j-phonewave;
      };
    };
  };

  config = lib.mkMerge [
    { system.build.tabs6GnssTry = import ./try.nix { inherit pkgs; gnss = cfg.package; }; }
    (lib.mkIf cfg.enable {
      services.geoclue2.enableNmea = lib.mkForce true;
      # GeoClue opens this source for clients that ask for "exact" only. The time zone
      # and dark mode ask for the city, and do not start it.
      environment.etc."geoclue/conf.d/90-tabs6-gnss.conf".text = ''
        [network-nmea]
        enable=true
        nmea-socket=/run/tabs6-gnss/nmea.sock
      '';
      # With its NMEA source on, GeoClue also takes positions from any machine on the
      # network that offers them through Avahi, and no setting turns that off.
      services.dbus.packages = [
        (pkgs.writeTextDir "share/dbus-1/system.d/tabs6-gnss.conf" ''
          <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
           "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
          <busconfig>
            <policy user="geoclue">
              <deny send_destination="org.freedesktop.Avahi"/>
            </policy>
          </busconfig>
        '')
      ];

      # After this system has accepted itself: GPS must not decide about the way back
      # to LAST KNOWN GOOD.
      systemd.services.tabs6-boot-good.onSuccess = [ "tabs6-gnss.service" ];
      systemd.services.tabs6-gnss = {
        description = "GPS for GeoClue, from the modem";
        # GeoClue takes a whole processor when this stops while an app asks.
        restartIfChanged = false;
        path = lib.optional cfg.xtra.enable pkgs.curl;
        serviceConfig = {
          Type = "exec";
          ExecStart = "${lib.getExe cfg.package} serve" + lib.optionalString cfg.xtra.enable " --xtra ${state}";
          # When the modem goes away during a session, the program opens no other one until
          # the next start: a crash that GPS causes must not come in a loop.
          Restart = "no";
          TimeoutStopSec = 15;
          RuntimeDirectory = "tabs6-gnss";
          # Root gives the socket to group geoclue, and can do nothing else as root.
          CapabilityBoundingSet = "CAP_CHOWN";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          RestrictAddressFamilies = [ "AF_UNIX" "AF_QIPCRTR" ] ++ lib.optionals cfg.xtra.enable [ "AF_INET" "AF_INET6" ];
        } // lib.optionalAttrs cfg.xtra.enable {
          StateDirectory = "tabs6-gnss";
          StateDirectoryMode = "0700";
        };
      };
    })
  ];
}
