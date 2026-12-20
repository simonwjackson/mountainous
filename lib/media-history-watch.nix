{ config, lib, pkgs, ... }:
let
  name = "media-history-watch";
  baseline = "/var/lib/media-history-baseline";
  db = "${config.services.jellyfin.dataDir}/data/jellyfin.db";
  watch = pkgs.runCommand name { } ''
    mkdir "$out"
    cp ${../modules/media-history-watch.py} "$out/media-history-watch.py"
    cp ${../modules/media-custody-guard.py} "$out/media-custody-guard.py"
    cp ${../modules/media-custody-reconcile.py} "$out/media-custody-reconcile.py"
  '';
in
{
  options.mountainous.features.media-jellyfin.historyWatch.enable = lib.mkEnableOption
    "read-only monitoring of operator-selected stale Jellyfin history";

  config = lib.mkIf config.mountainous.features.media-jellyfin.historyWatch.enable {
    assertions = [
      {
        assertion = config.mountainous.features.media-jellyfin.enable;
        message = "History watch requires local media-jellyfin.";
      }
    ];
    systemd.timers.${name} = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "5min";
        OnUnitInactiveSec = "15min";
        AccuracySec = "1min";
      };
    };
    systemd.services.${name} = {
      description = "Check protected Jellyfin history keys without changing playback state";
      # Neither start Jellyfin nor gate its startup on history availability.
      after = [ "jellyfin.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.python3}/bin/python3 -I -B ${watch}/media-history-watch.py ${baseline} --check ${db} /var/lib/${name}";
        TimeoutStartSec = "90s";
        MemoryMax = "512M";
        CPUQuota = "50%";
        IOWeight = 10;
        Nice = 15;
        LimitCORE = 0;
        StateDirectory = name;
        StateDirectoryMode = "0700";
        UMask = "0077";
        User = "root";
        CapabilityBoundingSet = [ "CAP_DAC_READ_SEARCH" ];
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        PrivateDevices = true;
        PrivateNetwork = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        RestrictNamespaces = true;
        NoNewPrivileges = true;
        MemoryDenyWriteExecute = true;
        SystemCallFilter = [ "@system-service" "~@privileged" "~@mount" ];
        # SQLite probes fchown even for read-only WAL access. Deny it without killing the reader.
        SystemCallErrorNumber = "EPERM";
        SystemCallArchitectures = "native";
      };
    };
  };
}
