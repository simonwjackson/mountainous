# Every night identical files on a btrfs disk get the same blocks (share.py). The kernel compares every byte; no file is replaced or changed.
# Made for Fuji: the folders of the workers hold the same checkouts many times over, 19 of 52 GB on 2027-01-01.
# What it costs: one damaged block then hits every file that shares it, and a folder that goes frees less than its size.
let
  layer =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.shareFiles;
    in
    {
      options.mountainous.shareFiles = {
        folders = lib.mkOption {
          type = lib.types.listOf (lib.types.strMatching "/[^ ]+");
          description = "Folders on one btrfs disk. Only files of `user` are looked at.";
        };
        user = lib.mkOption { type = lib.types.str; };
        onCalendar = lib.mkOption {
          type = lib.types.str;
          description = "When it begins. Not while the nightly copies run.";
        };
        minutes = lib.mkOption {
          type = lib.types.ints.positive;
          default = 60;
          description = "It stops after so many, and the next night goes on.";
        };
        ask = lib.mkOption {
          type = lib.types.str;
          default = "";
          example = "127.0.0.1:4410";
          description = "A server beside it: when that answers slowly, this stops.";
        };
        notBeside = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "Lock file of a run that works on the same folders: when that holds it, this skips the night, and the other way round.";
        };
        notWith = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Units beside which it does not begin.";
        };
      };
      config = {
        systemd.services.share-files = {
          description = "Let identical files share their blocks";
          path = [ pkgs.btrfs-progs ];
          restartIfChanged = false;
          unitConfig.RequiresMountsFor = cfg.folders;
          serviceConfig = {
            Type = "oneshot";
            User = cfg.user;
            StateDirectory = "share-files";
            ExecCondition = lib.mkIf (cfg.notWith != [ ]) (
              pkgs.writeShellScript "not-beside" ''
                for unit in ${lib.escapeShellArgs cfg.notWith}; do
                  case $(${config.systemd.package}/bin/systemctl show -P ActiveState "$unit") in
                    active | activating) echo "$unit runs: not tonight"; exit 1 ;;
                  esac
                done
              ''
            );
            ExecStart = lib.escapeShellArgs (
              [
                "${pkgs.python3}/bin/python3"
                ./share.py
                "--record"
                "/var/lib/share-files/record.jsonl"
                "--minutes"
                cfg.minutes
              ]
              ++ lib.optionals (cfg.ask != "") [
                "--ask"
                cfg.ask
              ]
              ++ lib.optionals (cfg.notBeside != "") [
                "--not-beside"
                cfg.notBeside
              ]
              ++ cfg.folders
            );
            # A limit ended it: the next night goes on. No alarm.
            SuccessExitStatus = 4;
            TimeoutStartSec = "${toString (cfg.minutes + 15)}min";
            Nice = 19;
            IOSchedulingClass = "idle";
            Slice = "housekeeping.slice";
            # It keeps the names of a million files: 0.55 GB on Fuji.
            MemoryHigh = "1G";
            MemoryMax = "2G";
            NoNewPrivileges = true;
          };
        };
        systemd.timers.share-files = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = cfg.onCalendar;
        };
      };
    };
in
{
  nixos.modules.share-files = layer;

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.share-files = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/share-files-vm.nix { inherit pkgs layer; }
      );
    };
}
