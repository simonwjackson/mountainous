# Denial Settings -> PipeWire privacy metadata, GeoClue per-desktop-id rules
# and in-use status. These are desktop policy switches, not a sandbox.
{ lib, pkgs, ... }:
{
  services.pipewire.wireplumber.configPackages = [
    (pkgs.runCommand "nx809j-denial-privacy-wireplumber" { } ''
      install -Dm644 ${./denial/privacy/50-nx809j-privacy.conf} \
        $out/share/wireplumber/wireplumber.conf.d/50-nx809j-privacy.conf
      install -Dm644 ${./denial/privacy/nx809j-privacy.lua} \
        $out/share/wireplumber/scripts/nx809j-privacy.lua
    '')
  ];

  # GeoClue can use Denial's agent. Do not add the port's Phonewave GNSS or
  # select an external Wi-Fi positioning provider for the user.
  services.geoclue2 = {
    enable = true;
    enableDemoAgent = false;
    whitelistedAgents = [ "denial-portal" ];
    enableWifi = false;
    enableNmea = false;
    enableModemGPS = false;
    enable3G = false;
    enableCDMA = false;
  };
  # With every GeoClue source off, automatic-timezoned (base.nix) can never
  # get a location: GeoClue exits after 60 s idle and the daemon fails with
  # org.freedesktop.DBus.Error.NoReply at every boot (seen 2026-12-01). The
  # time zone is set by hand (timedatectl, or Denial Settings) instead.
  # TODO: enable it again when the phone has a location source (GNSS from
  # the modem: ModemManager's GPS start fails with QMI GeneralError while
  # the engine lock is set; the port's nx809j-gnss clears it).
  services.automatic-timezoned.enable = false;
  systemd.tmpfiles.rules = builtins.filter (line: line != "") (
    lib.splitString "\n" (builtins.readFile ./denial/privacy/nx809j-privacy.conf)
  );

  systemd.user.services.nx809j-privacy = {
    description = "Privacy switches and in-use status";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "wireplumber.service" ];
    wants = [ "wireplumber.service" ];
    unitConfig.ConditionUser = "simon";
    path = [ pkgs.pipewire ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${./denial/privacy/nx809j-privacy}";
      Restart = "on-failure";
      RestartSec = 2;
    };
  };
  systemd.services.nx809j-privacy-system = {
    description = "Privacy switches that need root";
    wantedBy = [ "multi-user.target" ];
    before = [ "geoclue.service" ];
    after = [
      "dbus.service"
      "systemd-tmpfiles-setup.service"
    ];
    path = [ pkgs.systemd ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${./denial/privacy/nx809j-privacy-system}";
      Restart = "on-failure";
      RestartSec = 5;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = "/run/nx809j-privacy";
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };
}
