# Backups of the password vault (vault.nix), away from home.
#
# Every 30 minutes the vault's host sends one encrypted restic snapshot to an
# Oracle server, so that the passwords survive the loss of the whole home:
#   - data/: a folder that Vaultwarden starts from as it is. The database in it
#     comes from SQLite's online backup, never from a copy of the live file;
#     beside it are the attachments, the Sends and the key that signs logins
#   - tailnet-identity/: so that a rebuilt host is still https://vault.<tailnet>
#   - the version of Vaultwarden, its settings, and docs/operations/vault.md
# The server does not stop for it (vault-dump.sh).
#
# The vault's host, root included, can add a snapshot and never change or
# delete one (../storage/backup/_lib/backup-store.nix, `appendOnly`). So
# nothing thins the old ones out by itself: that needs the password on the
# store, and the store does not have it. The vault is small; `vault-thin` on
# the store is for once a year, by hand.
#
# Nor does a run ever make the repository: when it is lost, a new empty one
# would look like a good day. It was made once, by hand (the runbook).
#
# Whoever is root on the store can still delete the copy, but not read it.
#
# The store is Yari and not Fuji: AI agents run on both, but on Yari only in
# containers, while Fuji's have an account on the machine itself.
#
# The password is in secrets/hosts/<vault's host>.yaml, vault-backup-password,
# and in Simon's recovery kit. The restore needs that, the copy, and any
# computer: no sops, no master key, no machine at home.
#
# Three alerts to the phone:
#   - a backup failed three times: the vault's host says so itself. Beszel
#     alone is not enough: it tells only the first failed unit of a host, and
#     any other one would hide this
#   - the store has no snapshot of the last 7 hours: it says so
#     itself, twice a day
#   - the vault does not answer: vault-watch.nix
#
# checks.vault-backup dumps, sends, restores and compares a small vault with
# the same scripts. Restore: docs/operations/vault.md.
{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  fleet = config.fleet;
  hosts = config.nixos.hosts;
  withLayer = layer: lib.attrNames (lib.filterAttrs (_: h: lib.elem layer h.layers) hosts);
  # They keep a copy of the store's repository (vault-pull.nix).
  pullers = withLayer "vault-pull";
  backups = lib: import ../storage/backup/_lib/backup-store.nix { inherit lib; };
  # The account on the store.
  account = "vault-backup";
  hostKeyAlias = "vault-backup-store";
  # On every copy that the timer makes. `vault-thin` looks at no other.
  tag = "vault";
  backupMinutes = 20;
  # Where the vault's host puts a snapshot together. The runbook names it.
  staging = "/var/lib/vault-backup-dump";
  identity = "/var/lib/tsnet-proxy-vault/tailnet";
  runbook = ../../docs/operations/vault.md;

  scripts =
    pkgs:
    let
      script =
        name: file: runtimeInputs:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            pkgs.coreutils
            pkgs.findutils
            pkgs.sqlite
          ]
          ++ runtimeInputs;
          text = builtins.readFile file;
        };
      manifest = script "vault-manifest" ./vault-manifest.sh [ ];
    in
    {
      inherit manifest;
      dump = script "vault-dump" ./vault-dump.sh [ manifest ];
      restore = script "vault-restore" ./vault-restore.sh [
        manifest
        pkgs.diffutils
        pkgs.restic
      ];
      # 48 copies a day are normal here, so it does not stop at two on one
      # day. It does stop at a date in the future, which would push good
      # copies out.
      thin = pkgs.writeShellApplication {
        name = "vault-thin";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.restic
        ];
        runtimeEnv = {
          TAG = tag;
          ARRIVAL_WINDOW = toString (60 * backupMinutes);
          KEEP = "--keep-within 30d --keep-within-daily 1y --keep-monthly 1000";
        };
        text = ''
          # Another one only for the test.
          export REPO="''${REPO:-/var/lib/${account}/repo}" OWNER="''${OWNER:-${account}}"
          set -- --doubles-seen "$@"
          ${builtins.readFile ../storage/backup/home-copy-thin.sh}
        '';
      };
      serve =
        let
          vaultwarden =
            (import inputs.nixpkgs-vaultwarden { system = pkgs.stdenv.hostPlatform.system; }).vaultwarden;
        in
        pkgs.writeShellApplication {
          name = "vault-serve";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.openssl
            vaultwarden
          ];
          runtimeEnv.WEB_VAULT_FOLDER = "${vaultwarden.webvault}/share/vaultwarden/vault";
          text = builtins.readFile ./vault-serve.sh;
        };
    };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      tools = scripts pkgs;
      problemsOf =
        host: system:
        let
          c = system.config;
          backup = c.services.restic.backups.vault;
          unit = c.systemd.services.restic-backups-vault;
          name = c.mountainous.features.vault-backup.store;
          store = self.nixosConfigurations.${name}.config;
          persisted = lib.concatMap (root: map (d: d.directory) root.directories) (
            lib.attrValues (store.environment.persistence or { })
          );
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        lib.optionals (c.services.restic.backups ? vault) (
          want (backup.timerConfig != null) "nothing starts the backup"
          ++ want (backup.paths == [ staging ]) "the backup is not the dump"
          ++ want (backup.pruneOpts == [ ]) "the vault's host deletes old backups"
          ++ want (!backup.initialize) "a lost repository would be made again, empty, and look good"
          ++ want (lib.hasInfix staging runbookText) "the runbook does not name the folder in a snapshot"
          ++ want (c.fileSystems."/".fsType != "tmpfs") "the dump is staged in memory"
          ++ want (
            (unit.serviceConfig.TimeoutStartSec or "infinity") != "infinity"
          ) "a hung backup never fails, so nobody hears of it"
          ++ want (lib.hasInfix "${account}-failed.service" unit.postStop) "a failed backup is told to nobody"
          ++ want (lib.elem "oracle-vm" hosts.${name}.layers) "the backup stays at home, on ${name}"
          ++ want (
            lib.elem "/var/lib/${account}" persisted || store.fileSystems."/".fsType != "tmpfs"
          ) "${name} loses the backups at a restart"
          ++ (backups lib).problems {
            inherit account host store;
            appendOnly = true;
            senderKey = fleet.hostKeys.${host};
            readerKeys = map (h: fleet.hostKeys.${h}) pullers;
          }
          ++ want (lib.any (h: h != host) pullers) "no other machine than ${host} and ${name} has a copy"
        );
      # The vault's host as it will be with stand-ins: a keeper runs the vault, here
      # or elsewhere, and the backup goes on from this machine's copy.
      kept = lib.mapAttrs (
        _: system:
        if system.config.mountainous ? vaultKeepers.vault then
          system
        else
          system.extendModules {
            modules = [
              {
                mountainous.vaultKeepers.vault = system.config.mountainous.vaultKeepers.vault-test // {
                  port = 8222;
                  peerPort = 8223;
                };
              }
            ];
          }
      ) (lib.filterAttrs (h: _: lib.elem "vault" (hosts.${h}.layers or [ ])) self.nixosConfigurations);
      keptProblems =
        host: system:
        let
          prepare = system.config.services.restic.backups.vault.backupPrepareCommand;
          want = ok: msg: lib.optional (!ok) "${host}, with stand-ins: ${msg}";
        in
        want (lib.hasInfix "/bin/vault-keeper export " prepare) "the backup does not ask the keeper"
        ++ want (!(lib.hasInfix "/var/lib/vaultwarden" prepare)) "the backup reads the files from before";
      problems =
        lib.concatLists (lib.mapAttrsToList problemsOf (self.nixosConfigurations))
        ++ lib.concatLists (lib.mapAttrsToList (h: s: problemsOf h s ++ keptProblems h s) kept);
      runbookText = builtins.readFile runbook;
    in
    {
      packages.vault-dump = tools.dump;
      packages.vault-restore = tools.restore;
      packages.vault-serve = tools.serve;

      checks.vault-backup-tries = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/vault-backup-tries.nix { inherit pkgs; }
      );

      # The wiring above, then the real scripts on a small vault: dump, send
      # through the append-only server, restore, compare. The sender must not
      # be able to delete, and a lost row or a lost file must fail the restore.
      checks.vault-backup =
        if problems != [ ] then
          throw "vault-backup:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand "vault-backup"
            {
              nativeBuildInputs = [
                tools.dump
                tools.manifest
                tools.restore
                tools.serve
                tools.thin
                pkgs.curl
                pkgs.jq
                pkgs.rclone
                pkgs.restic
                pkgs.rsync
                pkgs.sqlite
              ];
            }
            ''
              export ANSWER=${lib.escapeShellArg ((backups lib).serveOrReadOf pkgs account)}
              export ANSWER_HOME=/var/lib/${account}
              bash ${./_tests/vault-backup.sh}
              touch $out
            '';
    };

  # Every vault is backed up; there is no switch to forget.
  nixos.modules.vault =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.vault-backup;
      vaultwarden = config.services.vaultwarden;
      # With stand-ins (vault-keeper.nix) another machine can hold the vault. This
      # one then sends its own copy, which has every change that was saved. A copy
      # that is behind fails the run, and so does a keeper that does not run.
      kept = config.mountainous.vaultKeepers.vault or null;
      settings = config.mountainous.vaultKeeperSettings.vault;
      exported = "${staging}.copy";
      dump = lib.getExe (scripts pkgs).dump;
      collect =
        if kept == null then
          "${dump} ${staging} /var/lib/vaultwarden ${identity} ${about}"
        else
          ''
            rm -rf ${exported}
            trap 'rm -rf ${exported}' EXIT
            mkdir -m 0700 ${exported}
            ${lib.getExe config.mountainous.vaultKeeperPackage} export ${settings} ${exported}
            # Every machine has a node of its own, so there is no identity to keep.
            ${dump} ${staging} ${exported} /nonexistent ${about}
          '';
      secrets = config.sops.secrets;
      host = config.networking.hostName;
      failed = pkgs.writeShellApplication {
        name = "${account}-failed";
        runtimeInputs = [ self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync ];
        # VAULT_ALERT_PREFIX: "TEST: " for a test (docs/operations/vault.md).
        text = ''
          notify send --name ${account}-${host} \
            --summary "''${VAULT_ALERT_PREFIX:-}The password vault's backup failed" \
            --body "''${VAULT_ALERT_PREFIX:-}Three tries failed. It tries again at the next half hour. The copies from before are still on ${cfg.store}. On ${host}: journalctl -u restic-backups-vault."
        '';
      };
      way = lib.escapeShellArg (
        (backups lib).appendOnly {
          inherit account hostKeyAlias;
          inherit (cfg) store;
          hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
        }
      );
      # What the runbook wants to know of the server that made a snapshot.
      about = pkgs.runCommand "vault-about" { } ''
        mkdir $out
        ${
          if kept == null then
            ''
              echo ${vaultwarden.package.version} >$out/vaultwarden-version
              cp ${lib.head config.systemd.services.vaultwarden.serviceConfig.EnvironmentFile} $out/vaultwarden.env
            ''
          else
            ''
              echo ${kept.package.version} >$out/vaultwarden-version
              ${lib.getExe pkgs.jq} -r '.Server.Env | to_entries[] | "\(.key)=\(.value)"' ${settings} >$out/vaultwarden.env
            ''
        }
        cp ${runbook} $out/RESTORE.md
      '';
    in
    {
      options.mountainous.features.vault-backup.store = lib.mkOption {
        type = lib.types.str;
        default = "yari";
        description = "Host away from home that keeps the backups; it needs the vault-store layer.";
      };

      config = {
        environment.systemPackages = [
          # To put the vault's files on a new host.
          (scripts pkgs).restore
          # The emergency kit takes this password along (./_emergency-kit).
          (pkgs.writeShellScriptBin "vault-kit-password" ''
            exec ${pkgs.coreutils}/bin/cat ${secrets.vault-backup-password.path}
          '')
        ];
        security.sudo.extraRules = [
          {
            users = [ "simon" ];
            runAs = "root";
            commands = [
              {
                command = "/run/current-system/sw/bin/vault-kit-password \"\"";
                options = [ "NOPASSWD" ];
              }
            ];
          }
        ];
        sops.secrets.vault-backup-password = {
          sopsFile = ../../secrets/hosts/${config.networking.hostName}.yaml;
          mode = "0400";
        };
        programs.ssh.knownHosts.${hostKeyAlias}.publicKey = fleet.hostKeys.${cfg.store};
        systemd.tmpfiles.rules = [ "d ${staging} 0700 root root -" ];

        # Also makes `restic-vault`, restic with this repository and password.
        services.restic.backups.vault = {
          repository = "rclone:";
          extraOptions = [ way ];
          passwordFile = config.sops.secrets.vault-backup-password.path;
          paths = [ staging ];
          extraBackupArgs = [ "--tag ${tag}" ];
          backupPrepareCommand = ''
            #!${pkgs.runtimeShell}
            set -eu
            ${lib.getExe pkgs.restic} -o ${way} unlock || true
            ${collect}
          '';
          backupCleanupCommand = ''
            #!${pkgs.runtimeShell}
            ${pkgs.findutils}/bin/find ${staging} -mindepth 1 -delete
          '';
          # Read back and verify a part of the stored data on every run.
          runCheck = true;
          checkOpts = [ "--read-data-subset=5%" ];
          timerConfig = {
            # So often because Aka's disks are a RAID0, until other machines follow
            # the vault within seconds. It was every three hours on Unzen.
            OnCalendar = "*:05/30";
            RandomizedDelaySec = "2min";
            Persistent = true;
          };
        };
        # Upstream's timer waits for a reboot after the deploy that adds it.
        systemd.timers.restic-backups-vault.unitConfig.X-OnlyManualStart = lib.mkForce false;

        systemd.services."${account}-failed" = {
          description = "Tell Simon that the vault's backup failed";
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
            # The hub can be away for a moment too.
            Restart = "on-failure";
            RestartSec = "5min";
            TimeoutStartSec = "2min";
          };
        };

        systemd.services.restic-backups-vault = lib.mkMerge [
          # So a store that restarts is not an alert.
          (import ./_lib/tries.nix {
            inherit lib;
            systemd = config.systemd.package;
            unit = "restic-backups-vault";
            alert = "${account}-failed";
          })
          {
            after = [
              "tailscaled.service"
              (if kept == null then "vaultwarden.service" else "vault-keeper-vault.service")
            ];
            serviceConfig = {
              TimeoutStartSec = "${toString backupMinutes}min";
              Nice = 10;
            };
          }
        ];
      };
    };

  # The machine that keeps the backups. It sees only encrypted data.
  nixos.modules.vault-store =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }@args:
    let
      cfg = config.mountainous.features.vault-store;
      tools = scripts pkgs;
    in
    {
      options.mountainous.features.vault-store.client = lib.mkOption {
        type = lib.types.str;
        default = lib.head (withLayer "vault");
        defaultText = "the host with the vault layer";
        description = "The vault's host, which may store backups here.";
      };

      config = lib.mkMerge [
        ((backups lib).store {
          inherit account;
          inherit (cfg) client;
          appendOnly = true;
          readToo = lib.elem cfg.client pullers;
          title = "vault";
          clientKey = fleet.hostKeys.${cfg.client};
          unit = "restic-backups-vault";
          # Many runs; a run that fails says so itself, and at once.
          hours = 7;
          # Morning and evening in Denver.
          onCalendar = "03,15:30";
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        } args)
        {
          # A restore on this machine needs no download.
          environment.systemPackages = [
            pkgs.restic
            tools.restore
            tools.serve
            tools.thin
          ];
          # For somebody who has only this disk and the kit.
          systemd.tmpfiles.rules = [ "L+ /var/lib/${account}/RESTORE.md - - - - ${runbook}" ];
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
