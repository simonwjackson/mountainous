# See ../forgerie-falls.nix. Apart from it, so that the VM test needs no secrets.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mountainous.forgerieFalls;
  host = config.networking.hostName;
  option =
    default: description:
    lib.mkOption {
      type = lib.types.str;
      inherit default description;
    };
  failed = pkgs.writeShellApplication {
    name = "forgerie-falls-failed";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      cfg.notify
    ];
    # FORGERIE_ALERT_PREFIX: "TEST: " for a test.
    text = ''
      # The count runs every 5 min and fails as long as it goes on. One message for all of it.
      said=$STATE_DIRECTORY/said
      if [ -z "$(find "$said" -mmin -60 2>/dev/null)" ]; then
        if [ "''${MONITOR_EXIT_STATUS:-3}" = 3 ]; then
          summary="Forgerie keeps falling" body="Its server fell at least three times in 30 minutes. It starts again by itself each time."
        else
          summary="Nobody counts Forgerie's falls" body="The count failed."
        fi
        notify send --name forgerie-falls-${host} --summary "''${FORGERIE_ALERT_PREFIX:-}$summary" \
          --body "''${FORGERIE_ALERT_PREFIX:-}$body On ${host}: journalctl -u forgerie-falls."
      fi
      touch "$said"
    '';
  };
in
{
  options.mountainous.forgerieFalls = {
    url = option config.mountainous.notifications.server "The notification server.";
    notify = lib.mkOption {
      type = lib.types.package;
      description = "notify-sync.";
    };
    tokenFile = option config.sops.secrets.notify-agent-token.path "Its token.";
    buttonTokenFile = option config.sops.secrets.notify-button-token.path "Its token for buttons.";
  };

  config = {
    systemd.services.forgerie-falls = {
      description = "Fails when Forgerie's server keeps falling";
      onFailure = [ "forgerie-falls-failed.service" ];
      path = [ pkgs.gawk ];
      environment.APART = "300";
      script = ''
        set -o pipefail
        journalctl -q -o short-unix --no-pager --since=-30min USER_UNIT=forgerie-rs-server.service \
          MESSAGE_ID=5eb03494b6584870a536b337290809b3 | awk '
            { if (!n++) first = $1; last = $1 }
            END { if (n >= 3 && last - first >= ENVIRON["APART"]) { print "the server fell " n " times in 30 min"; exit 3 } }'
      '';
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        SupplementaryGroups = [ "systemd-journal" ];
      };
    };
    systemd.timers.forgerie-falls = {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "*:0/5";
    };
    systemd.services.forgerie-falls-failed = {
      description = "Tell Simon that Forgerie's server keeps falling";
      environment = {
        NOTIFY_URL = cfg.url;
        NOTIFY_TOKEN_FILE = "%d/token";
        NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe failed;
        DynamicUser = true;
        StateDirectory = "forgerie-falls";
        LoadCredential = [
          "token:${cfg.tokenFile}"
          "button:${cfg.buttonTokenFile}"
        ];
        # The hub can be away for a moment too.
        Restart = "on-failure";
        RestartSec = "5min";
        TimeoutStartSec = "2min";
      };
    };
  };
}
