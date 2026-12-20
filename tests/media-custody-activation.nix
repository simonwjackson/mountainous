# Check fixture only. Not a layer and never imported by a host.
{ pkgs, lib, plugin }:
let
  worker = mode: {
    path = [ pkgs.systemd ];
    serviceConfig = {
      Type = "exec";
      ExecStart = lib.escapeShellArgs [
        "${pkgs.python3}/bin/python3"
        "${../modules/media-custody-activation.py}"
        mode
        "${../modules/media-custody.py}"
        "${../scripts/media-scryer-common.py}"
      ];
      StateDirectory = "media-pipeline";
      StateDirectoryMode = "0700";
      UMask = "0077";
      StandardInput = if mode == "accept" then "socket" else "null";
      StandardOutput = "journal";
      StandardError = "journal";
      RuntimeMaxSec = if mode == "accept" then 38 else 50;
      Restart = "no";
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" ];
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
    };
  };
in
{
  systemd.services.jellyfin = {
    requires = [ "media-custody.socket" ];
    after = [ "media-custody.socket" ];
    serviceConfig.BindReadOnlyPaths = [ "${plugin}:/var/lib/jellyfin/plugins/MediaCustody" ];
  };
  systemd.sockets.media-custody.socketConfig = {
    ListenStream = "/run/media-custody.sock";
    Accept = true;
    SocketUser = "jellyfin";
    SocketMode = "0600";
    MaxConnections = 1;
    RemoveOnStop = true;
  };
  systemd.services."media-custody@" = worker "accept";
  systemd.services.media-custody-recover = worker "recover";
  systemd.timers.media-custody-recover = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnBootSec = "2min"; OnUnitInactiveSec = "1min"; };
  };
}
