{ ... }:
{
  nixos.modules.media-reliability =
    { config, lib, pkgs, ... }:
    let
      notify = config.mountainous.features.storage-alerts;
      cfg = config.mountainous.features.media-reliability;
    in
    {
      options.mountainous.features.media-reliability.subscriberTokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Path to an existing independent ntfy notify reader. Without one, receipt is unknown and acceptance fails.";
      };
      config = {
        systemd.timers.media-reliability = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "3min";
            OnUnitActiveSec = "60s";
            AccuracySec = "3s";
          };
        };
        systemd.services.media-reliability = {
          description = "Observe Unzen media deadlines, worker completion and subscriber receipt";
          path = [ pkgs.systemd ];
          environment = {
            NOTIFY_URL = notify.url;
            NOTIFY_TOKEN_FILE = "%d/token";
            NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.escapeShellArgs [
              "${pkgs.python3}/bin/python3"
              "${./media-reliability}/watch.py"
              "${../scripts/media-scryer-common.py}"
              "${./storage-alert.py}"
              "${notify.notify}/bin/notify"
            ];
            LoadCredential = [
              "token:${notify.tokenFile}"
              "button:${notify.buttonTokenFile}"
            ] ++ lib.optional (cfg.subscriberTokenFile != null) "subscriber:${cfg.subscriberTokenFile}";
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
  perSystem = { pkgs, ... }: {
    checks.media-reliability = pkgs.runCommand "media-reliability-tests" { nativeBuildInputs = [ pkgs.ffmpeg-headless ]; } ''
      cd ${./media-reliability}
      ${pkgs.python3}/bin/python3 -B -m unittest -v
      touch $out
    '';
  };
}
