{ ... }:
{
  nixos.modules.media-reliability =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      notify = config.mountainous.features.storage-alerts;
      cfg = config.mountainous.features.media-reliability;
      historyWatch = config.mountainous.features.media-jellyfin.historyWatch.enable or false;
    in
    {
      options.mountainous.features.media-reliability.subscriberTokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Path to an existing independent ntfy notify reader. Without one, receipt is unknown and acceptance fails.";
      };
      config = {
        systemd.timers.media-fixture = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* 00:01:00 UTC";
            Persistent = true;
          };
        };
        systemd.timers.media-reliability = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "3min";
            OnUnitActiveSec = "60s";
            AccuracySec = "3s";
          };
        };
        systemd.services =
          lib.genAttrs [ "media-fixture" "media-rehearsal" ] (name: {
            description = "Disposable local Scryer request through NZBFAST and Jellyfin";
            after = [ "media-vpn.service" ];
            requisite = [ "media-vpn.service" ];
            environment.TMPDIR = "/var/lib/${name}";
            path = [
              pkgs.iproute2
              pkgs.util-linux
              pkgs.ffmpeg-headless
              config.services.nzbfast.package
              config.services.scryer.package
              config.services.jellyfin.package
            ];
            serviceConfig = {
              Type = "oneshot";
              ExecStart =
                "${pkgs.python3}/bin/python3 ${./media-reliability}/daily.py"
                + lib.optionalString (name == "media-rehearsal") " --rehearsal";
              NetworkNamespacePath = "/run/netns/vpn";
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              InaccessiblePaths = [
                "/srv"
                "-/run/nscd"
                "-/var/lib/media-migration"
              ];
              DynamicUser = true;
              StateDirectory = name;
              StateDirectoryMode = "0700";
              UMask = "0077";
              PrivateTmp = true;
              ProtectHome = true;
              ProtectSystem = "strict";
              NoNewPrivileges = true;
              TimeoutStartSec = "12min";
              CPUQuota = "150%";
              MemoryMax = "2G";
              Nice = 19;
            };
          })
          // {
            media-reliability = {

              description = "Observe Unzen media deadlines, worker completion and subscriber receipt";
              path = [ pkgs.systemd ];
              after = lib.optional historyWatch "media-history-watch.service";
              environment = {
                MEDIA_HISTORY_WATCH = lib.mkIf historyWatch "1";
                NOTIFY_URL = notify.url;
                NOTIFY_TOKEN_FILE = "%d/token";
                NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
              };
              serviceConfig = {
                Type = "oneshot";
                ExecStart = lib.escapeShellArgs [
                  "${pkgs.python3}/bin/python3"
                  "${./media-reliability}/watch.py"
                  "${../../../scripts/media-scryer-common.py}"
                  "${../../storage/health/storage-alert.py}"
                  "${notify.notify}/bin/notify"
                ];
                LoadCredential = [
                  "token:${notify.tokenFile}"
                  "button:${notify.buttonTokenFile}"
                ]
                ++ lib.optional (cfg.subscriberTokenFile != null) "subscriber:${cfg.subscriberTokenFile}";
                StateDirectory = "media-reliability";
                StateDirectoryMode = "0700";
                UMask = "0077";
                TimeoutStartSec = "50s";
                NoNewPrivileges = true;
                ProtectHome = true;
                ProtectSystem = "strict";
                PrivateTmp = true;
                Nice = 10;
              };
            };
          };
      };
    };
  perSystem =
    { pkgs, ... }:
    {
      checks.media-reliability =
        pkgs.runCommand "media-reliability-tests" { nativeBuildInputs = [ pkgs.ffmpeg-headless ]; }
          ''
            cd ${./media-reliability}
            ${pkgs.python3}/bin/python3 -B -m unittest -v
            touch $out
          '';
    };
}
