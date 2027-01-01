# Room on the disk of a machine whose Nix store grows: the store gives way
# before anything else on the disk does, by need and not by week, the oldest
# first, and dev shells stay for a week. store-room.py says how;
# docs/decisions/store-room.md says why.
let
  # Whoever walks the store leaves every name it saw in the kernel's memory, booked to its unit, and what the unit leaves behind
  # stays when it has ended. Without a bound nix-gc held 5.6 GB on Zao and store-room 1.8 GB on Fuji (2026-12-27); a machine full
  # of names stalls when something wants memory. Within 1 GB a walk over Zao's 4.5 million names took 224 s, about as long as
  # without. No MemoryMax: it could end a clean-up in the middle.
  names.serviceConfig = {
    MemoryHigh = "1G";
    Slice = "housekeeping.slice";
  };
  # A switch would stop a run and wait for the next one to end, longer than `fleet switch` waits.
  names.restartIfChanged = false;
  slices = ../_lib/background-slices.nix;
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
      weights =
        cpu: io:
        "${pkgs.systemd}/bin/systemctl set-property --runtime housekeeping.slice CPUWeight=${toString cpu} IOWeight=${toString io}";
      usual = config.systemd.slices.housekeeping.sliceConfig;
    in
    {
      imports = [ slices ];
      options.mountainous.storeRoom = {
        floorGiB = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 0;
          description = "What others on this disk count on, when that is more than a tenth of it.";
        };
        oldStartBytes = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Free-space threshold and target for old garbage, in bytes.";
        };
        youngStartBytes = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Do not take young garbage at or above this many free bytes.";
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

        systemd.services.store-room = lib.recursiveUpdate names {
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
                "--urgent"
                (weights 100 100)
              ]
              ++ lib.optionals (cfg.oldStartBytes != null) [
                "--old-start-bytes"
                (toString cfg.oldStartBytes)
              ]
              ++ lib.optionals (cfg.youngStartBytes != null) [
                "--young-start-bytes"
                (toString cfg.youngStartBytes)
              ]
              ++ lib.optionals (cfg.oldGenerations != null) [
                "--generations"
                cfg.oldGenerations
              ]
            );
            # However it ended.
            ExecStopPost = weights usual.CPUWeight usual.IOWeight;
            # It ends by itself after 20 minutes (--minutes), between two batches; this is for one that hangs. systemd has no
            # RuntimeMaxSec for a oneshot.
            TimeoutStartSec = "45min";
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
  # Its timer is on or off elsewhere (server.nix); the bound holds wherever it runs.
  nixos.modules.base = {
    imports = [ slices ];
    systemd.services.nix-gc = names;
  };

  perSystem =
    { pkgs, lib, ... }:
    {
      # With what Fuji had on record on 2026-12-29, when it cleaned without end.
      checks.store-room = pkgs.runCommand "store-room" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        python3 ${./_tests/test_store_room.py} ${./store-room.py} ${./_tests/fuji-2026-12-29.json}
        touch $out
      '';
      checks.store-room-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/store-room-vm.nix { inherit pkgs storeRoom; }
      );
    };
}
