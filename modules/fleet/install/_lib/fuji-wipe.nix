# The program `fuji-wipe`: fuji-wipe.sh with the format of disks/fuji.nix.
{
  lib,
  pkgs,
  disko,
}:
let
  layout = import ../../../../disks/fuji.nix {
    # Replaced by the disk that is named on the command line.
    device = "/@DISK@";
    rootSize = "4G";
  };
  # Whatever lies in a new partition from before goes, before disko looks whether there is something to keep.
  part = "disko.devices.disk.main.content.partitions";
  empty =
    name:
    lib.setAttrByPath (lib.splitString "." "${part}.${name}.content.preCreateHook") ''
      wipefs -qa /dev/disk/by-partlabel/disk-main-${name}
    '';
  volumes = layout.disko.devices.disk.main.content.partitions.root.content.subvolumes;
  # An outer one before those inside it.
  names = lib.sort (a: b: volumes.${a}.mountpoint < volumes.${b}.mountpoint) (lib.attrNames volumes);
in
pkgs.writeShellApplication {
  name = "fuji-wipe";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.diffutils
    pkgs.findutils
    pkgs.gnugrep
    pkgs.gnused
    pkgs.util-linux
    pkgs.btrfs-progs
    pkgs.systemd
    pkgs.procps
  ];
  runtimeEnv = {
    SUBVOLUMES = pkgs.writeText "subvolumes" (
      lib.concatMapStrings (n: "${lib.removePrefix "/" n} ${volumes.${n}.mountpoint}\n") names
    );
    FORMAT = (import "${disko}/lib" { inherit lib; }).formatScript (lib.foldl lib.recursiveUpdate layout
      [
        (empty "ESP")
        (empty "root")
      ]
    ) pkgs;
  };
  excludeShellChecks = [ "SC2015" ];
  text = builtins.readFile ./fuji-wipe.sh;
}
