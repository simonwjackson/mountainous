# Denial Settings -> PipeWire privacy metadata, GeoClue per-desktop-id rules
# and in-use status. These are desktop policy switches, not a sandbox.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  services.pipewire.wireplumber.configPackages = [
    (pkgs.runCommand "nx809j-denial-privacy-wireplumber" { } ''
      install -Dm644 ${../../denial/_session/denial/privacy/50-nx809j-privacy.conf} \
        $out/share/wireplumber/wireplumber.conf.d/50-nx809j-privacy.conf
      install -Dm644 ${../../denial/_session/denial/privacy/nx809j-privacy.lua} \
        $out/share/wireplumber/scripts/nx809j-privacy.lua
    '')
  ];

  # GeoClue can use Denial's agent. Do not add the port's Phonewave GNSS.
  #
  # Wi-Fi positioning through BeaconDB (nixpkgs' default geoProviderUrl) is
  # on, so the time zone follows the network (Simon, 2026-12-13): the GPS
  # bridge alone had never produced a fix, and automatic-timezoned never
  # moved off the install's zone. GeoClue sends nearby access points to
  # BeaconDB only when a client asks for location; the per-app switches
  # (nx809j-privacy) still decide which apps may ask. The 3G source stays
  # off: it goes through ModemManager's location API, and dmail owns the
  # modem (nixos-nx809j modem.nix); the GNSS comes from dmail's NMEA socket.
  #
  # automatic-timezoned (base.nix) needs one more agent. GeoClue holds every
  # GetClient until an agent for the caller's user has registered, system
  # component or not (gclue-service-manager.c, on_client_info_new_ready).
  # nixpkgs' automatic-timezoned module runs geoclue's demo agent as its user
  # for that, but leaves its whitelisting to enableDemoAgent, which is off
  # here (simon's agent is Denial's). Without it GeoClue refused the agent,
  # the demo agent drops that error, GetClient never returned, and GeoClue's
  # 60 s idle exit failed automatic-timezoned with D-Bus NoReply at every
  # boot (2026-12-01). The whitelist is a desktop id each agent states for
  # itself, so this adds no reach beyond what any local process already has.
  services.geoclue2 = {
    enable = true;
    enableDemoAgent = false;
    whitelistedAgents = [
      "denial-portal"
    ]
    ++ lib.optional config.services.automatic-timezoned.enable "geoclue-demo-agent";
    enableWifi = true;
    enableNmea = lib.mkDefault false;
    enableModemGPS = false;
    enable3G = false;
    enableCDMA = false;
  };
  systemd.tmpfiles.rules = builtins.filter (line: line != "") (
    lib.splitString "\n" (builtins.readFile ../../denial/_session/denial/privacy/nx809j-privacy.conf)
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
      ExecStart = "${pkgs.python3}/bin/python3 ${../../denial/_session/denial/privacy/nx809j-privacy}";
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
      ExecStart = "${pkgs.python3}/bin/python3 ${../../denial/_session/denial/privacy/nx809j-privacy-system}";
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
