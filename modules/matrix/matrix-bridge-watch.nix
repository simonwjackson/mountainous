# Notices when a bridge has lost Simon's account, and tells his phone.
#
# A bridge keeps running when its network refuses it, so neither systemd nor
# Beszel sees it: LinkedIn was signed out from 19 December 2026 and Discord
# refused from 23 December, and nobody heard of it. Every five minutes
# matrix-bridge-watch.py asks each bridge for the state of the account and
# checks that data comes in from the network; the script says why both. An
# outage of 30 minutes is one notification through ntfy, the end of it another.
#
# It does not leave a failed unit for an outage: Beszel reports only the first
# failed unit of a host, so a service that stays signed out would hide a failed
# backup. The unit fails only when the watch itself cannot do its work, and
# then Beszel does report it.
#
# Every bridge built with modules/matrix/_lib/matrix-bridge.nix is watched; there is no list to
# forget. To see what it found: journalctl -u matrix-bridge-watch.
{ self, ... }:
let
  name = "matrix-bridge-watch";
  stateDir = "/var/lib/${name}";
  secretName = bridge: "matrix-${bridge}-provisioning-secret";
  # What the script reads: matrix is mountainous.features.matrix of a host.
  settings =
    {
      lib,
      host,
      server,
      matrix,
    }:
    {
      inherit host;
      user = "@${matrix.admin}:${server}";
      bridges = lib.mapAttrsToList (bridge: b: {
        name = bridge;
        inherit (b) title;
        url = b.listener;
        api = if b.provisioning == null then "legacy" else "v3";
        unit = "mautrix-${bridge}";
        user = "mautrix-${bridge}";
      }) matrix.bridges;
    };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            matrix = c.mountainous.features.matrix;
            unit = c.systemd.services.${name}.serviceConfig;
            units = lib.filter (lib.hasPrefix "mautrix-") (lib.attrNames c.systemd.services);
            watched =
              (settings {
                inherit lib host matrix;
                server = c.services.matrix-synapse.settings.server_name;
              }).bridges;
            persisted = lib.concatMap (root: map (d: d.directory) root.directories) (
              lib.attrValues (c.environment.persistence or { })
            );
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          lib.optionals c.services.matrix-synapse.enable (
            want (map (b: b.unit) watched == units) "a bridge runs that nobody watches"
            ++ want (lib.all (
              b: c.systemd.services.${b.unit}.serviceConfig.User == b.user
            ) watched) "a bridge runs as another user than the watch looks for"
            ++ want (lib.all (
              b: lib.elem "${b.name}:${c.sops.secrets.${secretName b.name}.path}" unit.LoadCredential
            ) watched) "the watch cannot ask a bridge: its provisioning secret is missing"
            ++ want (c.systemd.timers ? ${name}) "nothing starts the watch"
            # In a user namespace the kernel hides whose connections they are.
            ++ want (!(unit.PrivateUsers or false)) "the watch cannot see the bridges' connections"
            ++ want (
              lib.elem stateDir persisted || c.fileSystems."/".fsType != "tmpfs"
            ) "a restart of the host forgets which outages were told"
          )
        ) self.nixosConfigurations
      );
    in
    {
      checks.${name} =
        if problems != [ ] then
          throw "${name}:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand name { nativeBuildInputs = [ pkgs.python3 ]; } ''
            python3 ${./_tests/test_matrix_bridge_watch.py} ${./matrix-bridge-watch.py}
            touch $out
          '';
    };

  # Every Matrix host is watched, as it is backed up.
  nixos.modules.matrix =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      matrix = config.mountainous.features.matrix;
      secrets = config.sops.secrets;
      notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
      configFile = pkgs.writeText "${name}.json" (
        builtins.toJSON (settings {
          inherit lib matrix;
          host = config.networking.hostName;
          server = config.services.matrix-synapse.settings.server_name;
        })
      );
    in
    {
      config = lib.mkMerge [
        {
          users.groups.${name} = { };
          users.users.${name} = {
            isSystemUser = true;
            group = name;
          };

          systemd.services.${name} = {
            description = "Tell Simon when a Matrix bridge has lost his account";
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            environment = {
              NOTIFY_URL = config.mountainous.notifications.server;
              NOTIFY_TOKEN_FILE = "%d/notify-token";
              NOTIFY_BUTTON_TOKEN_FILE = "%d/notify-button";
            };
            serviceConfig = {
              Type = "oneshot";
              ExecStart = lib.concatStringsSep " " [
                "${pkgs.python3}/bin/python3 ${./matrix-bridge-watch.py}"
                "--config ${configFile}"
                "--secrets %d"
                "--state ${stateDir}/state.json"
                "--notify ${notify}/bin/notify"
                "--ss ${pkgs.iproute2}/bin/ss"
              ];
              User = name;
              Group = name;
              StateDirectory = name;
              StateDirectoryMode = "0700";
              LoadCredential = [
                "notify-token:${secrets.notify-agent-token.path}"
                "notify-button:${secrets.notify-button-token.path}"
              ]
              ++ map (bridge: "${bridge}:${secrets.${secretName bridge}.path}") (lib.attrNames matrix.bridges);
              TimeoutStartSec = "10min";
              CPUWeight = lib.mkDefault 50;
              CapabilityBoundingSet = "";
              NoNewPrivileges = true;
              PrivateDevices = true;
              PrivateTmp = true;
              ProtectHome = true;
              ProtectSystem = "strict";
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              # Netlink lists the connections. No PrivateUsers: it would hide
              # whose they are.
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
                "AF_NETLINK"
                "AF_UNIX"
              ];
              RestrictSUIDSGID = true;
              SystemCallArchitectures = "native";
              UMask = "0077";
            };
          };
          systemd.timers.${name} = {
            wantedBy = [ "timers.target" ];
            timerConfig.OnCalendar = "*:0/5";
          };
        }

        # A tmpfs root would forget which outages were told.
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
            [
              {
                directory = stateDir;
                user = name;
                group = name;
                mode = "0700";
              }
            ];
        })
      ];
    };
}
