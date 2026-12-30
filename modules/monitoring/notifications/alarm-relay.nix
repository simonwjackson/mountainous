# The second way for alarms. ntfy runs on Rakku, and so does Beszel: when that
# machine is dead, no alarm of the fleet arrived, not even the one about it.
#
# This runs on the Matrix host, another machine, and writes into one room there:
#   - a copy of an alarm that ntfy did not take. `notify` sends it here by itself
#     (_packages/notify-sync/secondway.go); nothing changes for its callers
#   - "Rakku does not answer", after 5 minutes, and once more when it is back
#
# It knows its own network from a dead Rakku by asking other machines.
#
# No new secret: senders show the agents' ntfy token, which every server has. The
# port is open on the tailnet only. When this machine is dead, ntfy still works.
#
# Nobody would notice when this way is broken, because it is not used. So another
# machine (layer alarm-relay-look) asks once a day whether an alarm would arrive, and
# tells the usual way when not.
#
# checks.alarm-relay runs it with a real Matrix server and without any ntfy.
{ self, ... }:
let
  user = "alarm-relay";
  folder = "/var/lib/${user}";
  port = 2587;
  layer =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.alarm-relay;
      url = "http://127.0.0.1:${toString cfg.matrixPort}";
      hardened = {
        User = user;
        Group = user;
        UMask = "0077";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ReadWritePaths = [ folder ];
      };
      option = type: description: lib.mkOption { inherit type description; };
      inherit (lib.types) listOf package str;
    in
    {
      options.mountainous.features.alarm-relay = {
        package = option package "notify-sync.";
        ntfy = option str "The ntfy that it stands in for.";
        machine = option str "HOST:PORT that answers when that machine is on.";
        witnesses = option (listOf str) "HOST:PORT of other machines, to know whether this one is cut off.";
        reader = option str "Matrix user who reads the alarms.";
        matrixPort = option lib.types.port "Synapse's port on this machine.";
        tokenFile = option str "The agents' ntfy token.";
        registrationSecretFile = option str "Synapse's registration secret, for the setup alone.";
      };
      config = lib.mkMerge [
        {
          users.groups.${user} = { };
          users.users.${user} = {
            isSystemUser = true;
            group = user;
          };
          systemd.tmpfiles.rules = [ "d ${folder} 0700 ${user} ${user} -" ];
          networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];

          systemd.services.alarm-relay-setup = {
            description = "Make the room for the alarms, once";
            requires = [ "matrix-synapse.service" ];
            after = [
              "matrix-synapse.service"
              "matrix-synapse-admin-user.service"
            ];
            unitConfig = {
              ConditionPathExists = "!${folder}/room";
              # Three tries and no more: a run can leave something behind.
              StartLimitBurst = 3;
              StartLimitIntervalSec = "1d";
              OnSuccess = "alarm-relay.service";
            };
            serviceConfig = hardened // {
              Type = "oneshot";
              LoadCredential = [ "secret:${cfg.registrationSecretFile}" ];
              ExecStart = "${pkgs.python3}/bin/python3 ${./alarm-relay-setup.py} ${url} %d/secret ${folder} ${lib.escapeShellArg cfg.reader}";
              Restart = "on-failure";
              RestartSec = "30s";
            };
          };
          systemd.services.alarm-relay = {
            description = "Alarms into a Matrix room when ntfy does not take them";
            wantedBy = [ "multi-user.target" ];
            wants = [
              "alarm-relay-setup.service"
              "network-online.target"
            ];
            after = [
              "alarm-relay-setup.service"
              "matrix-synapse.service"
              "network-online.target"
            ];
            # Without the room it could only fail; the setup starts it.
            unitConfig.ConditionPathExists = "${folder}/room";
            # The hours in its texts.
            environment.TZ = "America/Denver";
            serviceConfig = hardened // {
              LoadCredential = [ "agent:${cfg.tokenFile}" ];
              ExecStart = lib.escapeShellArgs [
                "${cfg.package}/bin/alarm-relay"
                "--listen"
                ":${toString port}"
                "--ntfy"
                cfg.ntfy
                "--machine"
                cfg.machine
                "--witness"
                (lib.concatStringsSep "," cfg.witnesses)
                "--matrix"
                url
                "--reader"
                cfg.reader
                "--state"
                folder
                "--token-file"
                "%d/agent"
              ];
              Restart = "always";
              RestartSec = "10s";
              MemoryMax = "64M";
            };
          };
        }
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."/permafrost".directories = [
            {
              directory = folder;
              user = user;
              group = user;
              mode = "0700";
            }
          ];
        })
      ];
    };
in
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        alarm-relay = import ./_tests/alarm-relay.nix {
          inherit layer pkgs;
          package = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        };
        alarm-relay-setup =
          pkgs.runCommand "alarm-relay-setup" { nativeBuildInputs = [ pkgs.python3 ]; }
            "python3 ${./_tests/test_alarm_relay_setup.py} ${./alarm-relay-setup.py} && touch $out";
      };
    };

  # From another machine, over the tailnet, as a sender would come.
  nixos.modules.alarm-relay-look =
    { config, pkgs, ... }:
    let
      secrets = config.sops.secrets;
    in
    {
      systemd.services.alarm-relay-look = {
        description = "Look whether an alarm would arrive without ntfy";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment = {
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        path = [ self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync ];
        script = ''
          for _ in 1 2 3; do
            if notify second-way; then exit 0; fi
            sleep 60
          done
          notify send --name alarm-relay-look --summary "The second way for alarms does not work" \
            --body "While Rakku is on, alarms still come. On yari: journalctl -u alarm-relay -u alarm-relay-setup"
          exit 1
        '';
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          LoadCredential = [
            "token:${secrets.notify-agent-token.path}"
            "button:${secrets.notify-button-token.path}"
          ];
          TimeoutStartSec = "6min";
        };
      };
      systemd.timers.alarm-relay-look = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # Morning in Denver.
          OnCalendar = "15:50";
          Persistent = true;
        };
      };
    };

  nixos.modules.alarm-relay =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      matrix = config.mountainous.features.matrix;
      secrets = config.sops.secrets;
    in
    {
      imports = [ layer ];
      mountainous.features.alarm-relay = {
        package = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        ntfy = config.mountainous.notifications.server;
        machine = "rakku:22";
        witnesses = [
          "aka:22"
          "fuji:22"
        ];
        reader = "@${matrix.admin}:${config.services.matrix-synapse.settings.server_name}";
        matrixPort = matrix.port;
        tokenFile = secrets.notify-agent-token.path;
        registrationSecretFile = secrets.matrix-registration-shared-secret.path;
      };
    };
}
