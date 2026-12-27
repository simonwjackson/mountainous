# Room on the disk of a machine whose Nix store grows: the store gives way
# before anything else on the disk does, by need and not by week, the oldest
# first, and dev shells stay for a week. store-room.py says how;
# docs/decisions/store-room.md says why.
let
  # Copies of project folders that nobody holds, a little every hour, on every machine that builds or serves: also where the
  # disk is large and nothing else is ever short.
  sourceCopies = {
    # Two layers bring it, and it counts once.
    key = "mountainous-source-copies";
    imports = [
      (
        { config, pkgs, ... }:
        {
          systemd.services.source-copies = {
            description = "Take old copies of project folders out of the Nix store";
            path = [ config.nix.package ];
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${pkgs.python3}/bin/python3 ${./store-room.py} --copies 300";
              CPUSchedulingPolicy = "idle";
              IOSchedulingClass = "idle";
            };
          };
          systemd.timers.source-copies = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = "hourly";
              RandomizedDelaySec = "30min";
              FixedRandomDelay = true;
            };
          };
        }
      )
    ];
  };
  storeRoom =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.storeRoom;
      gib = 1024 * 1024 * 1024;
    in
    {
      options.mountainous.storeRoom = {
        floorGiB = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 0;
          description = "What others on this disk count on, when that is more than a tenth of it.";
        };
        oldGenerations = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "14d";
          description = "When room is short, system generations older than this go too. null: none.";
        };
      };

      config = {
        # By need, not by week.
        nix.gc.automatic = lib.mkForce false;
        # The last defence, for a burst between two looks. Below every floor.
        nix.settings.min-free = 8 * gib;
        nix.settings.max-free = 12 * gib;

        systemd.services.store-room = {
          description = "Take old garbage out of the Nix store when the disk runs short";
          path = [ config.nix.package ];
          serviceConfig = {
            Type = "oneshot";
            StateDirectory = "store-room";
            ExecStart = lib.escapeShellArgs (
              [
                "${pkgs.python3}/bin/python3"
                "${./store-room.py}"
                "--floor-gib"
                (toString cfg.floorGiB)
                "--btrfs-room"
                "${../../storage/health/btrfs-room.py}"
                "--repair"
                "${pkgs.systemd}/bin/systemctl start btrfs-room.service"
              ]
              ++ lib.optionals (cfg.oldGenerations != null) [
                "--generations"
                cfg.oldGenerations
              ]
            );
            CPUSchedulingPolicy = "idle";
            IOSchedulingClass = "idle";
          };
        };
        systemd.timers.store-room = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:05/10";
        };
      };
    };
in
{
  nixos.modules.store-room = storeRoom;
  nixos.modules.server = sourceCopies;
  nixos.modules.launch = sourceCopies;

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.store-room-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/store-room-vm.nix { inherit pkgs storeRoom; }
      );
    };
}
