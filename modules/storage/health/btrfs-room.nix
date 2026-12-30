# Every machine with a btrfs looks every ten minutes whether its metadata still has
# room, and makes some when not (btrfs-room.py). When that does not help it
# fails, and Beszel reports the failed unit (mountainous.beszel.alarm).
let
  service = pkgs: {
    systemd.services.btrfs-room = {
      description = "Room for the metadata of btrfs";
      path = [ pkgs.btrfs-progs ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = "btrfs-room";
        ExecStart = "${pkgs.python3}/bin/python3 ${./btrfs-room.py} --repair --state /var/lib/btrfs-room";
        # A balance is root's. Nothing else is needed, and what runs beside it goes first.
        CapabilityBoundingSet = [ "CAP_SYS_ADMIN" ];
        NoNewPrivileges = true;
        PrivateNetwork = true;
        Slice = "housekeeping.slice";
        IOSchedulingClass = "idle";
      };
    };
    systemd.timers.btrfs-room = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # A burst took 0.8 GB within an hour. A look takes a twentieth of a second.
        OnCalendar = "*:0/10";
        # Not every machine at once, and each always at its own minute.
        RandomizedDelaySec = "5min";
        FixedRandomDelay = true;
      };
    };
  };
in
{
  nixos.modules.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    lib.mkIf (lib.any (fs: fs.fsType == "btrfs") (lib.attrValues config.fileSystems)) (service pkgs);

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.btrfs-room = pkgs.runCommand "btrfs-room" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        python3 ${./_tests/test_btrfs_room.py} ${./btrfs-room.py}
        touch $out
      '';
      checks.btrfs-room-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/btrfs-room-vm.nix {
          inherit pkgs;
          service = service pkgs;
        }
      );
    };
}
