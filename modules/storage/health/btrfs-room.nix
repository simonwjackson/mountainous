# Every machine with a btrfs looks once an hour whether its metadata still has
# room (btrfs-room.py). It fails when not, and Beszel reports the failed unit.
{
  nixos.modules.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    lib.mkIf (lib.any (fs: fs.fsType == "btrfs") (lib.attrValues config.fileSystems)) {
      systemd.services.btrfs-room = {
        description = "Room for the metadata of btrfs";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.python3}/bin/python3 ${./btrfs-room.py}";
          DynamicUser = true;
        };
      };
      systemd.timers.btrfs-room = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "hourly";
          RandomizedDelaySec = "5min";
        };
      };
    };

  perSystem =
    { pkgs, ... }:
    {
      checks.btrfs-room = pkgs.runCommand "btrfs-room" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        python3 ${./_tests/test_btrfs_room.py} ${./btrfs-room.py}
        touch $out
      '';
    };
}
