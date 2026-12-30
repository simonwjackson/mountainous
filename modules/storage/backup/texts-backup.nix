# Backups of the texts to the phone's own number.
#
# Nothing else has them: they go straight through the modem service dmail and
# not over the Matrix server (Whomever's ADR 0003). dmail keeps them on the
# phone, in /var/lib/dmail/store. So the phone sends an encrypted restic snapshot of
# that over SFTP to another machine, Aka by default (modules/storage/backup/_lib/backup-store.nix).
#
# Every 15 minutes the phone looks at two file times. It makes a snapshot when
# a text came or went since the last one, and once a day in any case. Without a
# way to the store it does nothing and tries again later. Without a messages.db
# it fails, and Beszel reports that (texts-backup-due.sh). The timer never wakes
# the phone, a backup never holds up dmail (texts-backup-dump.sh), and it ends
# by itself.
#
# The store never gets the password: secrets/hosts/<phone>.yaml,
# texts-backup-password. Simon's master key opens that file too, so the
# password survives the loss of the phone. Without it every backup is useless.
# Do not change it by hand: restic has its own command for that
# (`restic-texts key passwd`).
#
# The store says so through ntfy when no snapshot came for three days: a phone
# can be off for one.
#
# checks.texts-backup copies, backs up, loses and restores a small store with
# the same scripts. Restore: docs/operations/texts-backup.md.
{ config, self, ... }:
let
  fleet = config.fleet;
  backups = lib: import ./_lib/backup-store.nix { inherit lib; };
  # The account on the store.
  account = "texts-backup";
  hostKeyAlias = "texts-backup-store";
  # dmail's STORE (Phonewave, services/modem/dmail/src/config.rs). Until Denial
  # 0.7.12 it was the folder above. modules/devices/asama/_system/mobile-data.nix
  # refuses a dmail that does not keep its texts here.
  dmail = "/var/lib/dmail/store";
  # On the phone: the copy that goes into the backup, and when the last good
  # one began.
  own = "/var/lib/${account}";
  staging = "${own}/copy";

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
            pkgs.gnugrep
          ]
          ++ runtimeInputs;
          text = builtins.readFile file;
        };
      tables = script "texts-backup-tables" ./texts-backup-tables.sh [ pkgs.sqlite ];
    in
    {
      dump = script "texts-backup-dump" ./texts-backup-dump.sh [
        pkgs.sqlite
        tables
      ];
      due = script "texts-backup-due" ./texts-backup-due.sh [ pkgs.bash ];
      one-store = script "texts-one-store" ./texts-one-store.sh [ ];
      # `dmail-state` and `texts-restore`, for root on the phone. The two
      # scripts lie in one folder, where the second looks for the first, and
      # run by hand from there too. The phone has no sqlite3 on its PATH.
      by-hand = pkgs.runCommand "texts-by-hand" { } ''
        install -Dm755 ${./dmail-state.sh} $out/libexec/dmail-state.sh
        install -Dm755 ${./texts-restore.sh} $out/libexec/texts-restore.sh
        patchShebangs $out/libexec
        mkdir $out/bin
        for name in dmail-state texts-restore; do
          printf '#!%s\nPATH=%s:$PATH exec %s "$@"\n' ${pkgs.runtimeShell} ${pkgs.sqlite.bin}/bin \
            $out/libexec/$name.sh >$out/bin/$name
          chmod +x $out/bin/$name
        done
      '';
      drill = script "texts-restore-drill" ./texts-restore-drill.sh [
        pkgs.gawk
        pkgs.restic
        pkgs.sqlite
        tables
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
            cfg = c.mountainous.features.texts-backup;
            unit = c.systemd.services.restic-backups-texts;
            store = self.nixosConfigurations.${cfg.store}.config;
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          lib.optionals (c.services.restic.backups ? texts) (
            want (c.systemd.services ? dmail) "there is no dmail to back up"
            ++ want (c.fileSystems."/".fsType != "tmpfs") "the copy is staged in memory"
            ++ want (c.services.restic.backups.texts.timerConfig != null) "nothing starts the backup"
            ++ want (
              (unit.serviceConfig.TimeoutStartSec or "infinity") != "infinity"
            ) "a hung backup never ends"
            ++ want (unit.serviceConfig ? ExecCondition) "a phone out of reach counts as a failure"
            ++ want (c.systemd.timers ? texts-one-store) "texts in two places go unseen"
            ++ want (
              !(lib.any (lib.hasInfix "dmail") (unit.requires ++ unit.conflicts ++ unit.before))
            ) "the backup can hold up dmail"
            ++ want (cfg.store != host) "the backup stays on the machine it protects"
            ++ (backups lib).problems {
              inherit account host store;
              senderKey = fleet.hostKeys.${host};
            }
          )
        ) self.nixosConfigurations
      );
    in
    {
      packages.texts-restore-drill = tools.drill;

      # The wiring above, then the real scripts on a small store with invented
      # texts: copy, back up, restore, compare, with somebody writing all the
      # time. A lost text and a changed one must fail the drill.
      checks.texts-backup =
        if problems != [ ] then
          throw "texts-backup:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand "texts-backup"
            {
              nativeBuildInputs = [
                tools.dump
                tools.due
                tools.one-store
                tools.drill
                pkgs.python3
                pkgs.restic
                pkgs.sqlite
              ];
            }
            ''
              bash ${./_tests/texts-backup.sh}
              touch $out
            '';

      # The restore as docs/operations/texts-backup.md has it, with systemd,
      # restic and a dmail that deletes pictures without a text, as the real
      # one does.
      checks.texts-restore = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/texts-restore-vm.nix { inherit pkgs tools; }
      );
    };

  # The phone.
  nixos.modules.texts-backup =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.texts-backup;
      tools = scripts pkgs;
      sftp = (backups lib).sftp {
        inherit account hostKeyAlias;
        inherit (cfg) store;
        hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
      };
    in
    {
      options.mountainous.features.texts-backup.store = lib.mkOption {
        type = lib.types.str;
        default = "aka";
        description = "Host that keeps the backups; it needs the texts-backup-store layer.";
      };

      config = {
        sops.secrets.texts-backup-password = {
          sopsFile = ../../../secrets/hosts/${config.networking.hostName}.yaml;
          mode = "0400";
        };
        programs.ssh.knownHosts.${hostKeyAlias}.publicKey = fleet.hostKeys.${cfg.store};
        systemd.tmpfiles.rules = [
          "d ${own} 0700 root root -"
          "d ${staging} 0700 root root -"
        ];

        # Also makes `restic-texts`, restic with this repository and password.
        services.restic.backups.texts = {
          repository = "sftp:${account}@${cfg.store}:/repo";
          extraOptions = [ sftp ];
          passwordFile = config.sops.secrets.texts-backup-password.path;
          initialize = true;
          paths = [ staging ];
          # The time comes first: what dmail writes from now on is for the next
          # one. `unlock` removes only the lock of a run that died; a new
          # repository has none and says so.
          backupPrepareCommand = ''
            #!${pkgs.runtimeShell}
            set -eu
            ${pkgs.coreutils}/bin/touch ${own}/began
            ${lib.getExe pkgs.restic} -o ${sftp} unlock || true
            ${lib.getExe tools.dump} ${staging} ${dmail}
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
            OnCalendar = "*:00/15";
            RandomizedDelaySec = "1min";
          };
        };

        environment.systemPackages = [ tools.by-hand ];

        # Texts in two places, looked for once an hour. Not in the backup
        # itself, which must go on.
        systemd.services.texts-one-store = {
          description = "Are dmail's texts in one place";
          unitConfig.ConditionPathExists = "!/run/dmail-hold";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe tools.one-store} ${dmail}";
          };
        };
        systemd.timers.texts-one-store = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "hourly";
            RandomizedDelaySec = "1min";
          };
        };

        systemd.services.restic-backups-texts = {
          restartIfChanged = false;
          after = [ "tailscaled.service" ];
          # A way that breaks in the middle is no alert (Beszel reports failed
          # units). About 40 minutes of failures with the store in reach are:
          # the timer starts it four times an hour, and the restarts add to it.
          unitConfig = {
            StartLimitBurst = 6;
            StartLimitIntervalSec = "55min";
          };
          serviceConfig = {
            ExecCondition = "${lib.getExe tools.due} ${dmail} ${own}/good ${cfg.store}";
            # Only after a good run.
            ExecStartPost = "${pkgs.coreutils}/bin/mv ${own}/began ${own}/good";
            Restart = "on-failure";
            RestartMode = "direct";
            RestartSec = "10min";
            TimeoutStartSec = "10min";
            # Everything else on the phone comes first, a call above all.
            Nice = 19;
            Slice = "copies.slice";
            IOSchedulingClass = "idle";
            MemoryHigh = "256M";
          };
        };
      };
    };

  # The machine that keeps the backups. It sees only encrypted data.
  nixos.modules.texts-backup-store =
    {
      config,
      lib,
      pkgs,
      ...
    }@args:
    let
      cfg = config.mountainous.features.texts-backup-store;
    in
    {
      options.mountainous.features.texts-backup-store.client = lib.mkOption {
        type = lib.types.str;
        default = "asama";
        description = "The phone that may store backups here.";
      };

      config = lib.mkMerge [
        ((backups lib).store {
          inherit account;
          inherit (cfg) client;
          title = "texts";
          clientKey = fleet.hostKeys.${cfg.client};
          unit = "restic-backups-texts";
          hours = 72;
          # Morning in Denver.
          onCalendar = "15:10";
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        } args)
        # The drill, next to the data and away from the phone.
        { environment.systemPackages = [ (scripts pkgs).drill ]; }
      ];
    };
}
