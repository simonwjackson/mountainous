# forgerie-back on the chat server (layer forgerie-back): it watches whether the server and its runner are there, and whether a new build
# starts well. IT SWITCHES NOTHING: going back by itself is not in the program yet, it writes down what it would do. Its unit is the one of
# packaging/back in forgerie-rs.
#
# Its lines about the server and the runner go to Simon's phone (forgerie-presence), within a minute. It counts a process as gone after 45 s,
# and never while forgerie-update runs. The alarm on aka (forgerie-alarm.nix) asks from outside after 5 min, also when this whole machine is off.
#
# A try, with nothing stopped, as the account forgerie:
#   logger -t forgerie-back -p user.warning -- "event=forgerie_process_presence severity=warning status=missing process=server since=$(date +%s) commit=unknown test=true"
{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks.forgerie-presence = pkgs.runCommand "forgerie-presence" { nativeBuildInputs = [ pkgs.jq ]; } ''
        bash ${./_tests/presence.sh} ${./_lib/presence.sh} && touch $out
      '';
    };

  nixos.modules.forgerie-back =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      falls = config.mountainous.forgerieFalls;
      user = "forgerie";
      tell = pkgs.writeShellApplication {
        name = "forgerie-presence";
        runtimeInputs = [
          config.systemd.package
          pkgs.coreutils
          pkgs.jq
          self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync
        ];
        runtimeEnv = {
          HOST = config.networking.hostName;
          OWNER = toString config.users.users.${user}.uid;
        };
        text = builtins.readFile ./_lib/presence.sh;
      };
    in
    {
      systemd.user.services.forgerie-back = {
        description = "Watches Forgerie and each new build of it start (it switches nothing)";
        wantedBy = [ "default.target" ];
        unitConfig = {
          ConditionUser = user;
          StartLimitIntervalSec = 0;
        };
        environment = {
          FORGERIE_BACK_SERVER_UNIT = "forgerie-rs-server.service";
          FORGERIE_BACK_MAINTENANCE_UNIT = "forgerie-update.service";
          PATH = lib.mkForce "/run/current-system/sw/bin";
        };
        serviceConfig = {
          ExecStart = "${config.mountainous.forgerie.back}/bin/forgerie-back watch";
          Restart = "always";
          RestartSec = 5;
          SyslogIdentifier = "forgerie-back";
          StateDirectory = "forgerie-installs";
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          InaccessiblePaths = "/dev/shm";
          NoNewPrivileges = true;
          MemoryMax = "256M";
          MemorySwapMax = 0;
          TasksMax = 64;
          CPUWeight = 20;
        };
      };

      systemd.services.forgerie-presence = {
        description = "Tell Simon when forgerie-back misses the server or its runner";
        environment = {
          NOTIFY_URL = falls.url;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
          TZ = "America/Denver";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe tell;
          DynamicUser = true;
          StateDirectory = "forgerie-presence";
          SupplementaryGroups = [ "systemd-journal" ];
          LoadCredential = [
            "token:${falls.tokenFile}"
            "button:${falls.buttonTokenFile}"
          ];
          TimeoutStartSec = "3min";
        };
      };
      systemd.timers.forgerie-presence = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "minutely";
          AccuracySec = "5s";
        };
      };
    };
}
