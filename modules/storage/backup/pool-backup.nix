# Backups of what cannot be downloaded again on a pool, to disks beside it.
#
# Every night, one disk after the other, Borg adds one encrypted backup to the
# repository on each disk. Each disk has a repository of its own, a full copy; one
# is never copied from the other, so a mistake in one does not reach the other.
#
# A disk is known by its serial number and by the UUID of its file system. It is
# opened once, and everything goes through that handle (pool_backup_disk.py). A
# missing disk is a failed run and a message, never a write to the system disk.
#
# A backup counts only when it was compared with the pool, file by file, the pool is
# really mounted, no source lost much, and the clock did not jump. Until then its
# name begins with pending-, and nothing is thinned out.
#
# All of it stops when the processor or a disk is too hot, or does not say how hot
# it is (pool_backup_smart.py).
#
# After the backups, the checks that are due: `borg check --repository-only` once a
# week, on another weekday for each disk; one of `dataParts` parts of the newest
# backup read back and decrypted, also weekly; and once a month a few random files
# restored and compared with the pool.
#
# This covers a broken pool, a deleted file and a lost disk. It does not cover a
# fire or a theft, and whoever is root here can erase both disks.
#
# Messages go the way of every storage finding: the runs leave their findings in
# /var/lib/pool-backup, ../health/storage-health-probe.sh reads them, and
# storage-alerts tells the phone. It also says when a disk had no good backup for
# 48 hours, which covers a run that hangs and a timer that no longer starts.
#
# Setting up a disk, restoring, the passphrase: docs/operations/pool-backup.md.
# checks.pool-backup-vm does all of it on virtual USB disks.
{ config, ... }:
let
  alerts = config.nixos.modules.storage-alerts;
  module =
    {
      config,
      lib,
      pkgs,
      utils,
      ...
    }:
    let
      cfg = config.mountainous.features.pool-backup;
      host = config.networking.hostName;
      names = lib.attrNames cfg.disks;
      settings = pkgs.writeText "pool-backup.json" (
        builtins.toJSON {
          inherit (cfg)
            pool
            sources
            exclude
            disks
            idPrefix
            idSuffix
            bytes
            keep
            compression
            dataParts
            restoreFiles
            minFreePercent
            maxShrinkPercent
            restoreBytes
            maxCelsius
            poolDisks
            hwmon
            watchSeconds
            reserve
            passphraseFile
            ;
          inherit host;
          runbook = "${../../../docs/operations/pool-backup.md}";
        }
      );
      # Both programs open a disk through the same module.
      source = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./pool-backup.py
          ./pool-backup-format.py
          ./pool_backup_disk.py
          ./pool_backup_smart.py
        ];
      };
      tool =
        name: file: runtimeInputs:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            pkgs.coreutils
            pkgs.e2fsprogs
            pkgs.systemd
            pkgs.util-linux
          ]
          ++ runtimeInputs;
          runtimeEnv = {
            POOL_BACKUP_CONFIG = "${settings}";
            PYTHONUTF8 = "1";
            PYTHONDONTWRITEBYTECODE = "1";
          };
          text = ''exec ${pkgs.python3}/bin/python3 ${source}/${file} "$@"'';
        };
      backup = tool "pool-backup" "pool-backup.py" [
        pkgs.borgbackup
        pkgs.diffutils
        cfg.smartctl
      ];
      format = tool "pool-backup-format" "pool-backup-format.py" [ cfg.smartctl ];

      mountUnit = "${utils.escapeSystemdPath cfg.pool.mountPoint}.mount";
      unit = kind: disk: "pool-backup-${kind}-${disk}";
      work = kind: disk: timeout: {
        description = "${
          {
            run = "Back up the pool to";
            check = "Check the pool's backup on";
            selftest = "Long self-test of";
          }
          .${kind}
        } disk ${disk}";
        # A deploy neither stops nor starts a backup.
        restartIfChanged = false;
        # When the pool is unmounted, the run stops; it never mounts the pool.
        unitConfig.StopPropagatedFrom = [ mountUnit ];
        after = [ mountUnit ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe backup} ${kind} ${disk}";
          ExecStopPost = "${lib.getExe backup} stopped ${kind} ${disk}";
          LoadCredential = "passphrase:${cfg.passphraseFile}";
          StateDirectory = "pool-backup";
          RuntimeDirectory = "pool-backup";
          RuntimeDirectoryMode = "0700";
          RuntimeDirectoryPreserve = true;
          TimeoutStartSec = timeout;
          # The pool's own users come first.
          Nice = 19;
          CPUSchedulingPolicy = "idle";
          CPUWeight = "idle";
          IOSchedulingClass = "idle";
          IOWeight = 10;
          # Borg keeps one entry a file. With 4.0 million files it took 1.5 GB at
          # most (measured 2026-12-28) and a run capped at 2 GB went well; the pool had 3.5
          # million then, without what is left out. The comparison adds 0.2 GB. Over the
          # cap the run is killed, and that is a message.
          MemoryHigh = "3G";
          MemoryMax = "4G";
          MemorySwapMax = 0;
          # Everything but its state is read-only to it, the pool too.
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateNetwork = true;
          NoNewPrivileges = true;
        };
      };
    in
    {
      options.mountainous.features.pool-backup = {
        pool = {
          mountPoint = lib.mkOption {
            type = lib.types.str;
            description = "Where the pool is mounted.";
          };
          uuid = lib.mkOption {
            type = lib.types.str;
            description = "UUID of the pool's bcachefs file system.";
          };
        };
        sources = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          example = [ "photos" ];
          description = "What is backed up, relative to the pool. Each has to exist, else the run fails.";
        };
        exclude = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Folders or files inside the sources to leave out, relative to the pool.";
        };
        disks = lib.mkOption {
          description = "The backup disks. The name is part of unit names.";
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                serial = lib.mkOption {
                  type = lib.types.str;
                  description = "The disk's serial number.";
                };
                uuid = lib.mkOption {
                  type = lib.types.str;
                  description = "UUID of its file system, chosen ahead; pool-backup-format gives it to the disk.";
                };
                checkDay = lib.mkOption {
                  type = lib.types.enum [
                    "Mon"
                    "Tue"
                    "Wed"
                    "Thu"
                    "Fri"
                    "Sat"
                    "Sun"
                  ];
                  description = "The night of its weekly checks, which read the whole disk.";
                };
              };
            }
          );
        };
        idPrefix = lib.mkOption {
          type = lib.types.str;
          example = "ata-WDC_WD40NDZW-11BCSS0_";
          description = "What stands before the serial number in /dev/disk/by-id; it holds the model.";
        };
        idSuffix = lib.mkOption {
          type = lib.types.str;
          default = "";
        };
        bytes = lib.mkOption {
          type = lib.types.ints.positive;
          description = "Exact size of each disk; pool-backup-format takes no other.";
        };
        keep = lib.mkOption {
          type = lib.types.attrsOf lib.types.ints.positive;
          default = {
            daily = 7;
            weekly = 4;
            monthly = 12;
            yearly = 3;
          };
          description = "Old backups to keep, as in `borg prune --keep-<name>`.";
        };
        compression = lib.mkOption {
          type = lib.types.str;
          default = "auto,zstd,3";
        };
        dataParts = lib.mkOption {
          type = lib.types.ints.positive;
          default = 13;
          description = "One part is read back a week, so 13 is every file once a quarter.";
        };
        restoreFiles = lib.mkOption {
          type = lib.types.ints.positive;
          default = 30;
          description = "Random files to restore and compare each month, spread over the sources.";
        };
        restoreBytes = lib.mkOption {
          type = lib.types.ints.positive;
          default = 2000000000;
          description = "The monthly restore writes no more than this to the system disk.";
        };
        maxShrinkPercent = lib.mkOption {
          type = lib.types.ints.between 1 99;
          default = 20;
          description = ''
            When a source lost more of its files or bytes than this, against the most it
            had in a good backup of the last 30 days, the new one does not count and
            nothing is thinned out, until `pool-backup accept`.
          '';
        };
        poolDisks = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.str;
          description = "Each disk of the pool. One that is missing has no temperature, so nothing runs.";
        };
        maxCelsius = lib.mkOption {
          type = lib.types.submodule {
            options = lib.genAttrs [ "cpu" "disk" "ssd" ] (
              _: lib.mkOption { type = lib.types.ints.between 30 100; }
            );
          };
          default = {
            cpu = 90;
            disk = 55;
            ssd = 70;
          };
          description = ''
            A run, a check or a self-test does not start, or stops, with a message, when
            the processor, the backup disk or a disk of the pool is hotter in two looks 5 s
            apart, or when a temperature cannot be read.
          '';
        };
        watchSeconds = lib.mkOption {
          type = lib.types.ints.positive;
          default = 30;
          description = "Seconds between two looks at the temperatures.";
        };
        hwmon = lib.mkOption {
          type = lib.types.str;
          default = "/sys/class/hwmon";
          internal = true;
        };
        smartctl = lib.mkOption {
          type = lib.types.package;
          default = pkgs.smartmontools;
          internal = true;
        };
        minFreePercent = lib.mkOption {
          type = lib.types.ints.positive;
          default = 8;
          description = "Say so when less of a disk is free.";
        };
        reserve = lib.mkOption {
          type = lib.types.str;
          default = "20G";
          description = "Space that Borg never fills, so that a full disk can still be thinned out.";
        };
        passphraseFile = lib.mkOption {
          type = lib.types.str;
          description = "Runtime path of the repositories' passphrase.";
        };
        onCalendar = lib.mkOption {
          type = lib.types.str;
          default = "*-*-* 01:30:00 America/Denver";
        };
      };

      config = {
        assertions = [
          {
            assertion = lib.allUnique (
              lib.concatMap (d: [
                d.serial
                d.uuid
              ]) (lib.attrValues cfg.disks)
            );
            message = "pool-backup: each disk needs a serial number and a UUID of its own";
          }
        ];
        environment.systemPackages = [
          backup
          format
          pkgs.borgbackup
        ];
        # What the storage probe expects.
        environment.etc."pool-backup/disks".text = lib.concatStrings (
          lib.mapAttrsToList (name: disk: "${name} ${disk.serial}\n") cfg.disks
        );
        mountainous.features.storage-alerts.units = lib.concatMap (disk: [
          "${unit "run" disk}.service"
          "${unit "check" disk}.service"
          "${unit "selftest" disk}.service"
        ]) names;

        systemd.services =
          lib.listToAttrs (
            lib.concatMap (disk: [
              # The first run writes everything, about 16 hours at worst on USB 2.
              (lib.nameValuePair (unit "run" disk) (work "run" disk "30h"))
              (lib.nameValuePair (unit "check" disk) (work "check" disk "40h"))
              # By hand, before formatting. The slower disk says 11 hours.
              (lib.nameValuePair (unit "selftest" disk) (work "selftest" disk "30h"))
            ]) names
          )
          // {
            # One unit after the other, and no failure keeps the next from its turn.
            pool-backup = {
              description = "Back up the pool to each disk in turn, then check them";
              restartIfChanged = false;
              serviceConfig.Type = "oneshot";
              serviceConfig.TimeoutStartSec = "infinity";
              script = lib.concatMapStrings (name: "systemctl start ${name}.service || true\n") (
                map (unit "run") names ++ map (unit "check") names
              );
            };
          };
        systemd.timers.pool-backup = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = cfg.onCalendar;
            Persistent = true;
          };
        };
      };
    };
in
{
  nixos.modules.pool-backup = module;

  perSystem =
    {
      pkgs,
      lib,
      self',
      ...
    }:
    {
      checks = {
        pool-backup = pkgs.runCommand "pool-backup" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 ${./_tests/test_pool_backup.py} ${./.}
          touch $out
        '';
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        pool-backup-disk-vm = import ./_tests/pool-backup-disk-vm.nix { inherit pkgs; };
        pool-backup-vm = import ./_tests/pool-backup-vm.nix {
          inherit pkgs;
          backupModule = module;
          alertModule = alerts;
          notify = self'.packages.notify-sync;
        };
      };
    };
}
