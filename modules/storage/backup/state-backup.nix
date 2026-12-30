# Backups of what the services on a host keep, for hosts whose data nothing else
# holds. Built like the Matrix server's (modules/matrix/matrix-backup.nix): restic
# over SFTP to another machine, encrypted before it leaves; the store never gets
# the password. The host's file says what is in it:
#
#   mountainous.features.state-backup = { files = [ "/var/lib/x" ]; postgres = [ "y" ]; };
#
# Databases go as proper dumps, never as copies of the live file
# (state-backup-dump.sh). Nothing stops for it.
#
# A persisted folder below /var/lib that is neither in `files` nor in `notHere` fails
# the check, so that nobody forgets one.
#
# Before each run the host asks the store for its room. When less than `floorGB`
# would stay free it sends nothing and says so (state-backup-room.sh).
#
# Three alerts to the phone: a run failed three times or was stopped for room (the
# host says so), the failed unit (Beszel), and no new copy (the store looks daily).
#
# The password: secrets/state-backup/<host>.yaml. Simon's master key opens it, and
# the emergency kit (modules/vault/_emergency-kit) takes the locked file along.
#
# checks.state-backup runs the real scripts on a small host.
# Restore: docs/operations/state-backup.md.
{ config, self, ... }:
let
  fleet = config.fleet;
  hosts = config.nixos.hosts;
  backups = lib: import ./_lib/backup-store.nix { inherit lib; };
  account = "state-backup";
  staging = "/var/lib/${account}-dump";
  hostKeyAlias = "${account}-store";
  scripts =
    pkgs:
    let
      postgresql = pkgs.postgresql_16;
      script =
        name: runtimeInputs:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            pkgs.coreutils
            pkgs.findutils
            pkgs.gawk
            pkgs.gnugrep
            pkgs.gnused
          ]
          ++ runtimeInputs;
          text = builtins.readFile (./. + "/${name}.sh");
        };
    in
    {
      inherit postgresql;
      dump = script "state-backup-dump" [
        pkgs.sqlite
        pkgs.util-linux
        postgresql
      ];
      room = script "state-backup-room" [ ];
      drill = script "state-restore-drill" [
        pkgs.restic
        pkgs.sqlite
        postgresql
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
          host: _:
          let
            c = self.nixosConfigurations.${host}.config;
            cfg = c.mountainous.features.state-backup;
            unit = c.systemd.services.restic-backups-state;
            store = self.nixosConfigurations.${cfg.store}.config;
            persisted =
              c: lib.concatMap (root: map (d: d.directory) root.directories) (lib.attrValues (c.environment.persistence or { }));
            # On purpose or not at all: a folder that somebody adds must be in one of the lists.
            named = cfg.files ++ cfg.notHere;
            isBelow = dir: other: dir == other || lib.hasPrefix "${other}/" dir;
            forgotten = lib.filter (
              dir: lib.hasPrefix "/var/lib/" dir && !(lib.any (n: isBelow dir n || isBelow n dir) named)
            ) (persisted c);
            kept = c: dir: lib.elem dir (persisted c) || c.fileSystems."/".fsType != "tmpfs";
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          want (cfg.files != [ ]) "the backup holds no files"
          ++ want (forgotten == [ ]) "neither in the backup nor left out on purpose: ${toString forgotten}"
          ++ want (cfg.store != host) "the backup stays on the machine it protects"
          ++ want (
            store.mountainous.features.state-backup-store.client or null == host
          ) "${cfg.store} keeps no backups of it"
          ++ want (kept c staging) "the dumps are staged in memory"
          ++ want (kept store "/var/lib/${account}") "${cfg.store} loses the backups at a restart"
          ++ want (
            cfg.postgres == [ ]
            || c.services.postgresql.package.version == tools.postgresql.version
          ) "PostgreSQL is not the version the backup and the drill use"
          ++ want (c.services.restic.backups.state.timerConfig != null) "nothing starts the backup"
          ++ want ((unit.serviceConfig.TimeoutStartSec or "infinity") != "infinity") "a hung backup never fails, so nobody hears of it"
          ++ want (lib.elem "${account}-failed.service" unit.onFailure) "a failed backup is told to nobody"
          ++ (backups lib).problems {
            inherit account host store;
            senderKey = store.mountainous.features.state-backup-store.clientKey;
          }
        ) (lib.filterAttrs (_: h: lib.elem "state-backup" h.layers) hosts)
      );
    in
    {
      checks.state-backup =
        if problems != [ ] then
          throw "state-backup:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand "state-backup"
            {
              nativeBuildInputs = [
                tools.dump
                tools.room
                tools.drill
                tools.postgresql
                pkgs.restic
                pkgs.sqlite
              ];
            }
            ''
              bash ${./_tests/state-backup.sh}
              touch $out
            '';
    };

  nixos.modules.state-backup =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.state-backup;
      host = config.networking.hostName;
      secrets = config.sops.secrets;
      tools = scripts pkgs;
      hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
      sftp = (backups lib).sftp {
        inherit account hostKey hostKeyAlias;
        inherit (cfg) store;
      };
      paths = lib.types.listOf lib.types.str;
      lines = lib.concatStringsSep "\n";
      failed = pkgs.writeShellApplication {
        name = "${account}-failed";
        runtimeInputs = [ self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync ];
        text = ''
          notify send --name ${account}-${host} \
            --summary "The backup of ${host} failed" \
            --body "Three tries failed, or ${cfg.store} has too little room (${toString cfg.floorGB} GB must stay free). The older copies are still there. On ${host}: journalctl -u restic-backups-state."
        '';
      };
    in
    {
      options.mountainous.features.state-backup = {
        store = lib.mkOption {
          type = lib.types.str;
          description = "Host that keeps the backups; it needs the state-backup-store layer.";
        };
        files = lib.mkOption {
          type = paths;
          default = [ ];
          description = "Folders in the backup. SQLite databases below them are dumped.";
        };
        leaveOut = lib.mkOption {
          type = paths;
          default = [ ];
          description = "What below `files` stays out: whole paths, `*` within a name.";
        };
        notHere = lib.mkOption {
          type = paths;
          default = [ ];
          description = "Persisted folders that are not in the backup on purpose. checks.state-backup wants each one named here or in `files`.";
        };
        postgres = lib.mkOption {
          type = paths;
          default = [ ];
          description = "PostgreSQL databases to dump.";
        };
        onCalendar = lib.mkOption { type = lib.types.str; };
        keepLast = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1;
          description = "Newest snapshots to keep besides the daily, weekly and monthly ones.";
        };
        floorGB = lib.mkOption {
          type = lib.types.ints.positive;
          default = 15;
          description = "Room that must stay free on the store.";
        };
      };

      config = lib.mkMerge [
        {
          sops.secrets.state-backup-password = {
            sopsFile = ../../../secrets/state-backup + "/${host}.yaml";
            mode = "0400";
          };
          programs.ssh.knownHosts.${hostKeyAlias}.publicKey = fleet.hostKeys.${cfg.store};
          systemd.tmpfiles.rules = [ "d ${staging} 0700 root root -" ];

          mountainous.features.state-backup = {
            # Which number belongs to which account: a restore needs it.
            files = [ "/var/lib/nixos" ];
            # The backups themselves, what systemd and a deploy make again, and keys that sops brings.
            notHere = [
              "/var/lib/app-deploy"
              "/var/lib/${account}"
              staging
              "/var/lib/systemd"
              "/var/lib/vault-keys"
            ];
          };

          # Also makes `restic-state`, restic with this repository and password.
          services.restic.backups.state = {
            repository = "sftp:${account}@${cfg.store}:/repo";
            extraOptions = [ sftp ];
            passwordFile = secrets.state-backup-password.path;
            initialize = true;
            paths = [ staging ] ++ cfg.files;
            exclude = cfg.leaveOut;
            extraBackupArgs = [ "--exclude-file=${staging}/left-out" ];
            backupPrepareCommand = ''
              #!${pkgs.runtimeShell}
              set -euo pipefail
              export FILES=${lib.escapeShellArg (lines cfg.files)} LEAVE_OUT=${lib.escapeShellArg (lines cfg.leaveOut)} POSTGRES=${lib.escapeShellArg (lines cfg.postgres)}
              echo 'df /repo' |
                ${pkgs.openssh}/bin/sftp -q -b - ${(backups lib).optionsOf hostKey hostKeyAlias} ${account}@${cfg.store} |
                ${lib.getExe tools.room} ${toString cfg.floorGB} ${lib.escapeShellArgs cfg.files}
              ${lib.getExe pkgs.restic} -o ${sftp} unlock || true
              ${lib.getExe tools.dump} ${staging}
            '';
            backupCleanupCommand = ''
              #!${pkgs.runtimeShell}
              ${pkgs.findutils}/bin/find ${staging} -mindepth 1 -delete
            '';
            pruneOpts = [
              "--keep-last ${toString cfg.keepLast}"
              "--keep-daily 7"
              "--keep-weekly 4"
              "--keep-monthly 6"
            ];
            # Read back and verify a part of the stored data on every run.
            runCheck = true;
            checkOpts = [ "--read-data-subset=5%" ];
            timerConfig = {
              OnCalendar = cfg.onCalendar;
              RandomizedDelaySec = "5min";
              Persistent = true;
            };
          };
          # Upstream's timer waits for a reboot after the deploy that adds it.
          systemd.timers.restic-backups-state.unitConfig.X-OnlyManualStart = lib.mkForce false;

          systemd.services."${account}-failed" = {
            description = "Tell that the state backup failed";
            environment = {
              NOTIFY_URL = config.mountainous.notifications.server;
              NOTIFY_TOKEN_FILE = "%d/token";
              NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
            };
            serviceConfig = {
              Type = "oneshot";
              ExecStart = lib.getExe failed;
              DynamicUser = true;
              LoadCredential = [
                "token:${secrets.notify-agent-token.path}"
                "button:${secrets.notify-button-token.path}"
              ];
              Restart = "on-failure";
              RestartSec = "5min";
              TimeoutStartSec = "2min";
            };
          };

          systemd.services.restic-backups-state = {
            onFailure = [ "${account}-failed.service" ];
            after = [ "tailscaled.service" ] ++ lib.optional (cfg.postgres != [ ]) "postgresql.service";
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
              # The services come first.
              Nice = 10;
              CPUWeight = lib.mkDefault 50;
              IOWeight = lib.mkDefault 50;
              MemoryHigh = lib.mkDefault "512M";
            };
          };
        }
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
  nixos.modules.state-backup-store =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }@args:
    let
      cfg = config.mountainous.features.state-backup-store;
    in
    {
      options.mountainous.features.state-backup-store = {
        client = lib.mkOption {
          type = lib.types.str;
          description = "The host that may store backups here.";
        };
        clientKey = lib.mkOption {
          type = lib.types.str;
          default = fleet.hostKeys.${cfg.client};
          defaultText = "its key in fleet.hostKeys";
          description = "Its SSH host key. fleet.hostKeys names only hosts that send builds.";
        };
        hours = lib.mkOption {
          type = lib.types.ints.positive;
          description = "Say so when the newest copy is older: two runs and a little.";
        };
      };
      config = lib.mkMerge [
        ((backups lib).store {
          inherit account;
          inherit (cfg) client clientKey hours;
          title = "state";
          unit = "restic-backups-state";
          # Morning in Denver.
          onCalendar = "15:40";
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        } args)
        {
          environment.systemPackages = [ (scripts pkgs).drill ];
          systemd.tmpfiles.rules = [ "d /var/lib/${account}/drill 0700 ${account} ${account} -" ];
        }
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
            [ "/var/lib/${account}" ];
        })
      ];
    };
}
