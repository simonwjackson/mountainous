# Backups of the Matrix server (modules/matrix.nix) and its bridges.
#
# Every six hours the Matrix host sends one restic snapshot over SFTP to
# another machine, Aka by default:
#   - a dump of every Matrix database, bridges first (matrix-backup-dump.sh)
#   - Synapse's directory: the media store and the signing key
#   - the tailnet identity of the Matrix name, so that a rebuilt host is still
#     https://matrix.<tailnet>, the server name inside every Matrix ID
# Nothing stops for it. The bridges' configs and registrations are sops
# templates, so the flake already holds them.
#
# The Matrix host encrypts before it sends, and the store never gets the
# password: secrets/hosts/<matrix host>.yaml, matrix-backup-password. Without
# that password every backup is useless. Do not change it by hand: restic has
# its own command for that (`restic-matrix key passwd`).
#
# The Matrix host signs in with its own SSH host key, as the build federation
# does, to an account that can only use SFTP inside its own directory. It can
# still delete what it sent: whoever is root on the Matrix host can delete the
# backups.
#
# Two alerts, both to the phone through ntfy:
#   - a failed run leaves restic-backups-matrix.service failed, and Beszel
#     reports failed units on the Matrix host ("Failed services on <host>")
#   - the store looks once a day for a snapshot of the last 13 hours, two
#     runs, and says so itself when there is none. That covers a host or a
#     timer that no longer runs at all.
#
# checks.matrix-backup dumps, backs up and restores a small server with the
# same scripts. Restore: docs/operations/matrix-backup.md.
{ config, self, ... }:
let
  fleet = config.fleet;
  # The account, and its home, on the store.
  account = "matrix-backup";
  home = "/var/lib/${account}";
  # Where the Matrix host stages its dumps.
  staging = "/var/lib/matrix-backup-dump";
  hostKeyAlias = "matrix-backup-store";

  scripts =
    pkgs:
    let
      # The version the Matrix host runs: pg_dump and pg_restore must match it.
      postgresql = pkgs.postgresql_16;
      script =
        name: file: runtimeInputs:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            pkgs.coreutils
            pkgs.findutils
            postgresql
          ]
          ++ runtimeInputs;
          runtimeEnv.ROWS_SQL = "${./matrix-backup-rows.sql}";
          text = builtins.readFile file;
        };
    in
    {
      inherit postgresql;
      dump = script "matrix-backup-dump" ./matrix-backup-dump.sh [ pkgs.util-linux ];
      drill = script "matrix-restore-drill" ./matrix-restore-drill.sh [
        pkgs.gawk
        pkgs.gnugrep
        pkgs.restic
      ];
    };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      tools = scripts pkgs;
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            cfg = c.mountainous.features.matrix;
            synapse = c.services.matrix-synapse;
            backup = c.services.restic.backups.matrix;
            unit = c.systemd.services.restic-backups-matrix;
            store = self.nixosConfigurations.${cfg.backup.store}.config;
            keys = store.users.users.${account}.openssh.authorizedKeys.keys or [ ];
            persisted = lib.concatMap (root: map (d: d.directory) root.directories) (
              lib.attrValues (c.environment.persistence or { })
            );
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          lib.optionals synapse.enable (
            want (
              lib.sort lib.lessThan cfg.backup.databases
              == lib.sort lib.lessThan c.services.postgresql.ensureDatabases
            ) "the backup does not dump exactly the databases PostgreSQL makes"
            ++ want (
              lib.last cfg.backup.databases == "matrix-synapse"
            ) "Synapse is not dumped last (matrix-backup-dump.sh says why)"
            ++ want (
              c.services.postgresql.package.version == tools.postgresql.version
            ) "PostgreSQL is not the version the backup and the drill use"
            ++ want (
              lib.elem synapse.dataDir backup.paths
              && lib.hasPrefix "${synapse.dataDir}/" synapse.settings.signing_key_path
              && lib.hasPrefix "${synapse.dataDir}/" synapse.settings.media_store_path
            ) "the media store or the signing key is outside the backup"
            ++ want (
              lib.elem staging persisted || c.fileSystems."/".fsType != "tmpfs"
            ) "the dumps are staged in memory"
            ++ want (backup.timerConfig != null) "nothing starts the backup"
            ++ want (
              (unit.serviceConfig.TimeoutStartSec or "infinity") != "infinity"
            ) "a hung backup never fails, so nobody hears of it"
            ++ want (cfg.backup.store != host) "the backup stays on the machine it protects"
            ++ want (lib.any (lib.hasSuffix
              fleet.hostKeys.${host}
            ) keys) "${cfg.backup.store} does not let ${host} in"
            ++ want (
              lib.all (lib.hasPrefix "restrict ") keys
              && lib.hasInfix "Match User ${account}\n  ChrootDirectory ${home}\n  ForceCommand internal-sftp\n" store.services.openssh.extraConfig
            ) "the backup account on ${cfg.backup.store} can do more than SFTP in its directory"
            ++ want (
              store.systemd.timers ? matrix-backup-fresh
            ) "${cfg.backup.store} does not notice when backups stop"
          )
        ) self.nixosConfigurations
      );
    in
    {
      packages.matrix-restore-drill = tools.drill;

      # The wiring above, then the real scripts on a small server: dump, back
      # up, restore, compare. A lost row and a lost upload must fail the drill.
      checks.matrix-backup =
        if problems != [ ] then
          throw "matrix-backup:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand "matrix-backup"
            {
              nativeBuildInputs = [
                tools.dump
                tools.drill
                tools.postgresql
                pkgs.restic
              ];
            }
            ''
              bash ${../tests/matrix-backup.sh}
              touch $out
            '';
    };

  # Every Matrix host is backed up; there is no switch to forget.
  nixos.modules.matrix =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.matrix;
      dataDir = config.services.matrix-synapse.dataDir;
      hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
      ssh = lib.concatStringsSep " " [
        "ssh -F /dev/null"
        "-i ${hostKey}"
        "-o IdentitiesOnly=yes"
        "-o BatchMode=yes"
        "-o StrictHostKeyChecking=yes"
        "-o HostKeyAlias=${hostKeyAlias}"
        "-o ConnectTimeout=20"
        "-o ServerAliveInterval=30"
        "${account}@${cfg.backup.store}"
        "-s sftp"
      ];
      sftp = "sftp.command='${ssh}'";
    in
    {
      options.mountainous.features.matrix.backup = {
        store = lib.mkOption {
          type = lib.types.str;
          default = "aka";
          description = "Host that keeps the backups; it needs the matrix-backup-store layer.";
        };
        databases = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          readOnly = true;
          default = map (name: "mautrix-${name}") (lib.attrNames cfg.bridges) ++ [ "matrix-synapse" ];
          description = "Databases in the backup, in the order they are dumped.";
        };
      };

      config = lib.mkMerge [
        {
          sops.secrets.matrix-backup-password = {
            sopsFile = ../secrets/hosts/${config.networking.hostName}.yaml;
            mode = "0400";
          };

          programs.ssh.knownHosts.${hostKeyAlias}.publicKey = fleet.hostKeys.${cfg.backup.store};

          systemd.tmpfiles.rules = [ "d ${staging} 0700 root root -" ];

          # Also makes `restic-matrix`, restic with this repository and password.
          services.restic.backups.matrix = {
            repository = "sftp:${account}@${cfg.backup.store}:/repo";
            extraOptions = [ sftp ];
            passwordFile = config.sops.secrets.matrix-backup-password.path;
            initialize = true;
            paths = [
              staging
              dataDir
              "/var/lib/tsnet-proxy-${cfg.tailnetName}"
            ];
            # The dumps come first, so every upload they name is in the media
            # store when restic copies it. `unlock` removes only the lock of a
            # run that died; a new repository has none and says so.
            backupPrepareCommand = ''
              #!${pkgs.runtimeShell}
              set -eu
              ${lib.getExe pkgs.restic} -o ${sftp} unlock || true
              ${lib.getExe (scripts pkgs).dump} ${staging} ${dataDir} ${lib.escapeShellArgs cfg.backup.databases}
            '';
            backupCleanupCommand = ''
              #!${pkgs.runtimeShell}
              ${pkgs.findutils}/bin/find ${staging} -mindepth 1 -delete
            '';
            pruneOpts = [
              "--keep-last 8"
              "--keep-daily 14"
              "--keep-weekly 8"
              "--keep-monthly 12"
            ];
            # Read back and verify a part of the stored data on every run.
            runCheck = true;
            checkOpts = [ "--read-data-subset=5%" ];
            timerConfig = {
              OnCalendar = "00/6:20:00";
              RandomizedDelaySec = "5min";
              Persistent = true;
            };
          };
          # Upstream's timer waits for a reboot after the deploy that adds it.
          systemd.timers.restic-backups-matrix.unitConfig.X-OnlyManualStart = lib.mkForce false;

          systemd.services.restic-backups-matrix = {
            after = [
              "postgresql.service"
              "tailscaled.service"
            ];
            # Three tries, so a store that restarts is not an alert.
            unitConfig = {
              StartLimitBurst = 3;
              StartLimitIntervalSec = "5h";
            };
            serviceConfig = {
              Restart = "on-failure";
              RestartMode = "direct";
              RestartSec = "10min";
              TimeoutStartSec = "1h";
              # OpenClaw comes first on this host, as for Synapse.
              Nice = 10;
              CPUWeight = lib.mkDefault 50;
              IOWeight = lib.mkDefault 50;
              MemoryHigh = lib.mkDefault "512M";
            };
          };
        }

        # A tmpfs root would hold the dumps in memory.
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
            [
              {
                directory = staging;
                mode = "0700";
              }
            ];
        })
      ];
    };

  # The machine that keeps the backups. It sees only encrypted data.
  nixos.modules.matrix-backup-store =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.matrix-backup-store;
      host = config.networking.hostName;
      secrets = config.sops.secrets;
      notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
      fresh = pkgs.writeShellApplication {
        name = "matrix-backup-fresh";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          notify
        ];
        text = ''
          # restic adds one file here per snapshot and never rewrites it.
          if [ -n "$(find ${home}/repo/snapshots -type f -mmin -${toString (13 * 60)} -print -quit)" ]; then
            exit 0
          fi
          last=$(find ${home}/repo/snapshots -type f -printf '%TY-%Tm-%Td %TH:%TM UTC\n' | sort | tail -n 1 || true)
          notify send --name matrix-backup-${host} \
            --summary "No new Matrix backup from ${cfg.client}" \
            --body "The newest backup on ${host} is from ''${last:-never}. On ${cfg.client}: journalctl -u restic-backups-matrix."
          exit 1
        '';
      };
    in
    {
      options.mountainous.features.matrix-backup-store.client = lib.mkOption {
        type = lib.types.str;
        default = "yari";
        description = "The Matrix host that may store backups here.";
      };

      config = {
        users.groups.${account} = { };
        users.users.${account} = {
          isSystemUser = true;
          group = account;
          inherit home;
          openssh.authorizedKeys.keys = [ "restrict ${fleet.hostKeys.${cfg.client}}" ];
        };
        # sshd wants the root of a chroot to belong to root.
        systemd.tmpfiles.rules = [
          "d ${home} 0755 root root -"
          "d ${home}/repo 0700 ${account} ${account} -"
        ];
        services.openssh.extraConfig = lib.mkAfter ''
          Match User ${account}
            ChrootDirectory ${home}
            ForceCommand internal-sftp
          Match all
        '';

        # The drill, next to the data and away from the live server.
        environment.systemPackages = [ (scripts pkgs).drill ];

        systemd.services.matrix-backup-fresh = {
          description = "Report when Matrix backups stop arriving";
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          environment = {
            NOTIFY_URL = config.mountainous.notifications.server;
            NOTIFY_TOKEN_FILE = "%d/token";
            NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe fresh;
            User = account;
            Group = account;
            LoadCredential = [
              "token:${secrets.notify-agent-token.path}"
              "button:${secrets.notify-button-token.path}"
            ];
            TimeoutStartSec = "5min";
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
          };
        };
        systemd.timers.matrix-backup-fresh = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            # Morning in Denver.
            OnCalendar = "15:00";
            Persistent = true;
          };
        };
      };
    };
}
