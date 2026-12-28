# fuji's disk after its fresh install. Like disks/permafrost.nix, with three things that its btrfs of December 2026 taught:
#
# - 15 GB at the end stay without a partition. When btrfs runs out of room again, that part can be added at once, without a balance.
# - The chats, the agents' home, the code, the work copies and the caches are subvolumes of their own, so each has its own snapshots and
#   copies, or none (mountainous.areas in modules/hosts/fuji.nix). 150 snapshots over all of it had held 30 GB, most of it for work copies.
# - "ssd" by hand: Oracle's volume says that it is a turning disk (rotational=1) although it lies on NVMe, so btrfs would not take its
#   way for SSDs by itself. Not ssd_spread.
{ device, rootSize }:
let
  sub = mountpoint: {
    inherit mountpoint;
    mountOptions = [
      "compress=zstd:1"
      "noatime"
      "ssd"
    ];
  };
  home = "/var/lib/agents";
  chats = "/var/lib/forgerie";
in
{
  disko.devices = {
    nodev."/" = {
      fsType = "tmpfs";
      mountOptions = [
        "size=${rootSize}"
        "mode=755"
      ];
    };
    disk.main = {
      inherit device;
      type = "disk";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "1G";
            type = "EF00";
            priority = 1;
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          root = {
            end = "-15G";
            priority = 2;
            content = {
              type = "btrfs";
              extraArgs = [ "-f" ];
              subvolumes = {
                "/@nix" = sub "/nix";
                "/@permafrost" = sub "/permafrost";
                "/@tailscale" = sub "/var/lib/tailscale";
                "/@home" = sub "/home";
                "/@chats" = sub chats;
                "/@work" = sub "${chats}/workspaces";
                "/@agents" = sub home;
                "/@code" = sub "${home}/code";
                "/@cache" = sub "${home}/.cache";
              };
            };
          };
        };
      };
    };
  };
}
