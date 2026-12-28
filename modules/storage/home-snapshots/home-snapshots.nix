# Snapshots of /home every 15 minutes, kept two days, for a host on the
# permafrost disk layout. They undo an accident: a tree that somebody deleted
# or overwrote.
#
#   home-restore /home/<user>/<path>           as root: the times that have it, in UTC
#   home-restore /home/<user>/<path> <time>    as root: back as it was then
#
# Three things keep a snapshot as it was, and each run checks them: it is read
# only; its top folder is root's, since the owner of that one may switch read
# only off; and only root can enter the folder that holds them all.
#
# When the disk runs short, the oldest go first (prune.sh), down to the last
# hour. Subvolumes inside /home are never part of a snapshot: `outside` names
# the caches and build folders, and `builds` the places where node_modules and
# target folders become subvolumes by themselves (outside.sh).
#
# A subvolume that is mounted below /home (`inner`: chats, code) is in no snapshot of
# /home; it gets its own, with its own rhythm (inner.sh). When metadata has little room
# the oldest of those go, never /home's, and it fails when that does not help or when
# little of the disk is in no chunk. It never balances.
#
# This is no backup: it is the same disk. modules/storage/backup/home-copy.nix is one.
{ config, self, ... }:
let
  hosts = config.nixos.hosts;
in
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.home-snapshots =
        let
          check =
            name: _:
            let
              c = self.nixosConfigurations.${name}.config;
              cfg = c.mountainous.features.home-snapshots;
              unit = c.systemd.services.home-snapshots.serviceConfig;
              wheel = lib.filterAttrs (_: u: lib.elem "wheel" u.extraGroups) c.users.users;
            in
            assert c.fileSystems."/home".fsType == "btrfs";
            assert c.systemd.timers.home-snapshots.timerConfig.OnCalendar == "*:00/15";
            # Root's own: no account for the snapshots, and no sudo rule.
            assert !(unit ? User);
            # An account that the snapshots protect from could else delete them.
            assert !(lib.any (u: wheel ? ${u}) (lib.attrNames cfg.builds));
            name;
          named = lib.filterAttrs (_: h: lib.elem "home-snapshots" h.layers) hosts;
        in
        pkgs.runCommand "home-snapshots" { } ''
          echo ${lib.escapeShellArg (lib.concatStringsSep " " (lib.mapAttrsToList check named))} > $out
        '';
      checks.home-snapshots-inner =
        pkgs.runCommand "home-snapshots-inner" { INNER = ./_scripts/inner.sh; }
          ''
                # As a machine gets it: writeShellApplication refuses more than a shell does, and only a build shows that.
            test -x ${
              lib.getExe (
                pkgs.writeShellApplication {
                  name = "home-snapshots-inner";
                  text = builtins.readFile ./_scripts/inner.sh;
                }
              )
            }
            bash ${./_tests/inner.sh} && touch $out
          '';
      # The same two scripts on a real btrfs: what deleting gives back, and a restore of a whole subvolume.
      checks.home-snapshots-btrfs = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        pkgs.testers.runNixOSTest {
          name = "home-snapshots-btrfs";
          nodes.machine = {
            boot.supportedFilesystems = [ "btrfs" ];
            virtualisation.diskSize = 6000;
            environment.systemPackages = [
              pkgs.btrfs-progs
              pkgs.gawk
            ];
          };
          testScript = ''
            machine.succeed("INNER=${./_scripts/inner.sh} RESTORE=${./_scripts/restore.sh} WORK=/root/w bash ${./_tests/btrfs.sh} >&2")
          '';
        }
      );
    };

  nixos.modules.home-snapshots =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.home-snapshots;
      inherit (lib) mkOption types;
      gib = 1024 * 1024 * 1024;
      dir = "/permafrost/snapshots";
      script =
        name: file: runtimeInputs:
        pkgs.writeShellApplication {
          name = "home-snapshots-${name}";
          runtimeInputs = [
            pkgs.btrfs-progs
            pkgs.coreutils
            pkgs.findutils
          ]
          ++ runtimeInputs;
          text = builtins.readFile file;
        };
      prune = script "prune" ./_scripts/prune.sh [ pkgs.gawk ];
      restore = script "restore" ./_scripts/restore.sh [ pkgs.util-linux ];
      inner = script "inner" ./_scripts/inner.sh [ pkgs.gawk ];
      line =
        name: one: "${name} ${one.path} ${toString one.every} ${toString one.all} ${toString one.hourly}";
      outside = script "outside" ./_scripts/outside.sh [ pkgs.git ];
      settings = pkgs.writeText "btrbk-home.conf" ''
        timestamp_format      long
        snapshot_dir          ${dir}
        snapshot_create       always
        snapshot_preserve_min ${cfg.keep}
        snapshot_preserve     no
        lockfile              /run/lock/btrbk-home.lock
        subvolume /home
          snapshot_name home
      '';
      folders = lib.concatLists (
        lib.mapAttrsToList (user: paths: map (path: { inherit user path; }) paths) cfg.outside
      );
    in
    {
      options.mountainous.features.home-snapshots = {
        keep = mkOption {
          type = types.str;
          default = "2d";
          description = "How long every snapshot stays, in btrbk's words.";
        };
        minFreeGiB = mkOption {
          type = types.ints.positive;
          default = 20;
          description = "With less free than this, the oldest snapshots go early.";
        };
        outside = mkOption {
          type = types.attrsOf (types.listOf types.str);
          default = { };
          description = "Per account: folders in its home that become subvolumes, so no snapshot has them.";
        };
        minUnassignedGiB = mkOption {
          type = types.ints.positive;
          default = 15;
          description = "With less of the disk in no chunk than this, home-snapshots-inner fails, which is an alarm. It deletes nothing for that: snapshots give no chunk back.";
        };
        minMetadataGiB = mkOption {
          type = types.ints.positive;
          default = 4;
          description = "With less room for metadata than this, the oldest snapshots of `inner` go; when that does not help, home-snapshots-inner fails.";
        };
        inner = mkOption {
          default = { };
          description = "Subvolumes mounted below /home that get snapshots of their own, by the name of these.";
          type = types.attrsOf (
            types.submodule {
              options = {
                path = mkOption {
                  type = types.strMatching "/home/[^ ]+[^/ ]";
                  description = "Where it is mounted.";
                };
                every = mkOption {
                  type = types.ints.positive;
                  default = 15;
                  description = "Minutes between two snapshots, in steps of 15.";
                };
                all = mkOption {
                  type = types.ints.positive;
                  default = 3;
                  description = "Hours for which every one stays.";
                };
                hourly = mkOption {
                  type = types.ints.positive;
                  default = 48;
                  description = "Hours for which the first of each hour stays.";
                };
              };
            }
          );
        };
        builds = mkOption {
          type = types.attrsOf (types.listOf types.str);
          default = { };
          description = "Per account: folders in its home below which node_modules and target stay out of the snapshots.";
        };
      };

      config = {
        environment.systemPackages = [
          pkgs.btrbk
          (pkgs.writeShellScriptBin "home-restore" ''
            export SNAPSHOTS_OF=${
              lib.escapeShellArg (
                lib.concatStringsSep "\n" (lib.mapAttrsToList (n: o: "${n} ${o.path}") cfg.inner)
              )
            }
            exec ${lib.getExe restore} "$@"
          '')
        ];

        # For the bad day: whoever logs in sees how to get something back.
        users.motd = ''

          Something deleted? Every 15 minutes a snapshot of /home, kept ${cfg.keep}. As root:
            home-restore /home/<user>/<path>          the times that have it
            home-restore /home/<user>/<path> <time>   back as it was then; overwrites nothing
          From another machine: ssh -F /dev/null root@${config.networking.hostName} home-restore ...
          More, and the copy on another machine: docs/operations/home-copy.md in mountainous.

        '';

        systemd.services.home-snapshots = {
          description = "Snapshot /home and drop the old ones";
          unitConfig.RequiresMountsFor = [
            "/home"
            "/permafrost"
          ];
          path = [
            pkgs.btrfs-progs
            pkgs.coreutils
            pkgs.util-linux
          ];
          script = ''
            [ -e ${dir} ] || btrfs subvolume create ${dir}
            chown root:root ${dir}
            chmod 0700 ${dir}
            # A restore that runs holds the lock, and then nothing is deleted.
            exec 9>/run/lock/home-restore.lock
            keep=
            if flock --exclusive --nonblock 9; then
              # What a killed restore left: with the lock, none runs.
              rm -rf /home/.home-restore.??????
              ${lib.getExe prune} ${dir} home ${toString (cfg.minFreeGiB * gib)} 4
            else
              echo "a restore runs: no snapshot is deleted now"
              keep=--preserve
            fi
            ${lib.getExe pkgs.btrbk} -c ${settings} $keep run
            for one in ${dir}/home.*; do
              [ "$(btrfs property get "$one" ro)" = ro=true ] && [ "$(stat -c %u "$one")" = 0 ] ||
                { echo "$one can be changed" >&2; exit 1; }
            done
          '';
          serviceConfig = {
            Type = "oneshot";
            Nice = 10;
            IOSchedulingClass = "best-effort";
            IOSchedulingPriority = 6;
            TimeoutStartSec = "10min";
          };
        };
        systemd.timers.home-snapshots = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*:00/15";
            AccuracySec = "1s";
          };
        };

        systemd.services.home-snapshots-inner = lib.mkIf (cfg.inner != { }) {
          description = "Snapshot the subvolumes below /home, and keep room on the disk";
          unitConfig.RequiresMountsFor = [ "/permafrost" ] ++ lib.mapAttrsToList (_: o: o.path) cfg.inner;
          path = [ pkgs.util-linux ];
          script = ''
            # A restore that runs holds the lock, and then nothing is deleted; the next look is in 15 minutes.
            exec 9>/run/lock/home-restore.lock
            flock --exclusive --nonblock 9 || { echo "a restore runs: not now"; exit 0; }
            ${lib.getExe inner} ${dir} ${toString (cfg.minMetadataGiB * gib)} ${
              toString (cfg.minUnassignedGiB * gib)
            } <<'LINES'
            ${lib.concatStringsSep "\n" (lib.mapAttrsToList line cfg.inner)}
            LINES
          '';
          serviceConfig = {
            Type = "oneshot";
            Nice = 10;
            IOSchedulingClass = "best-effort";
            IOSchedulingPriority = 6;
            TimeoutStartSec = "10min";
          };
        };
        systemd.timers.home-snapshots-inner = lib.mkIf (cfg.inner != { }) {
          wantedBy = [ "timers.target" ];
          # Not together with /home's.
          timerConfig.OnCalendar = "*:05/15";
        };

        # Before the first snapshot, and before anything fills the folders.
        systemd.services.home-snapshots-folders = lib.mkIf (folders != [ ]) {
          description = "Make the caches in the homes subvolumes of their own";
          wantedBy = [ "multi-user.target" ];
          before = [ "home-snapshots.service" ];
          unitConfig.RequiresMountsFor = [ "/home" ];
          path = [
            pkgs.btrfs-progs
            pkgs.coreutils
            pkgs.util-linux
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          # As the owner: root would follow a link that he put there.
          script = lib.concatMapStrings (
            { user, path }:
            let
              full = lib.escapeShellArg "${config.users.users.${user}.home}/${path}";
              as = "setpriv --reuid=${user} --regid=${config.users.users.${user}.group} --clear-groups";
            in
            ''
              if [ -d ${full} ] && [ "$(stat -c %i ${full})" != 256 ]; then
                ${as} rmdir ${full} 2>/dev/null || echo "${path} of ${user} is not empty and stays in the snapshots" >&2
              fi
              if [ ! -e ${full} ]; then
                ${as} mkdir -p "$(dirname ${full})"
                ${as} btrfs subvolume create ${full}
              fi
            ''
          ) folders;
        };

        systemd.services.home-snapshots-outside = lib.mkIf (cfg.builds != { }) {
          description = "Take node_modules and target folders out of the snapshots";
          script = lib.concatStrings (
            lib.mapAttrsToList (user: paths: ''
              ${pkgs.util-linux}/bin/setpriv --reuid=${user} \
                --regid=${config.users.users.${user}.group} --clear-groups \
                ${pkgs.coreutils}/bin/env HOME=${config.users.users.${user}.home} \
                ${lib.getExe outside} ${
                  lib.concatMapStringsSep " " (p: lib.escapeShellArg "${config.users.users.${user}.home}/${p}") paths
                }
            '') cfg.builds
          );
          serviceConfig = {
            Type = "oneshot";
            Nice = 19;
            IOSchedulingClass = "idle";
          };
        };
        systemd.timers.home-snapshots-outside = lib.mkIf (cfg.builds != { }) {
          wantedBy = [ "timers.target" ];
          # Five minutes before each snapshot.
          timerConfig.OnCalendar = "*:10/15";
        };
      };
    };
}
