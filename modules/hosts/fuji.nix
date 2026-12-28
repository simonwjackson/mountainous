# Oracle Cloud Ampere A1 VM (aarch64), on the permafrost layer: the chat
# server, where Forgerie and its agents run (since 2026-12-26). It builds
# nothing since 2026-12-25 (Simon: "Fuji stops being a builder now"); until
# then it was the fleet's main ARM builder. See docs/plans/fuji-permafrost.md.
let
  # A kernel with both btrfs fixes for ARM (modules/storage/health/btrfs-room.py, MENDED). The flake's nixpkgs of Sep 23 has 6.18.53. This
  # goes when nixpkgs is updated past 6.18.68. Only the kernel comes from here, ready built from the public cache.
  kernels = builtins.fetchTree {
    type = "github";
    owner = "NixOS";
    repo = "nixpkgs";
    rev = "08188e72276848880a783b2a36619fe3766f3173";
    narHash = "sha256-RyqXT19cGiIB62mtaHsO+FqelbvC+LbF0q211xQyCxY=";
  };
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMKdNZb6qncSHcALFxtzADCDSEt+03VLhRQmNSn+rHa2";
in
{
  # Its identity as a build client: it sends every build away.
  fleet.hostKeys.fuji = hostKey;

  nixos.hosts.fuji = {
    system = "aarch64-linux";
    layers = [
      "server"
      "permafrost"
      "oracle-vm"
      "send-builds"
      "store-room"
    ];
    module = { lib, pkgs, ... }: {
      # The Oracle boot volume, by WWN.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-360dcd7caf93c46798175207d39b51cf7";
      mountainous.permafrost.layout = ../../disks/fuji.nix;
      boot.kernelPackages = (import kernels { system = "aarch64-linux"; }).linuxPackages_6_18;

      # The bare system of the fresh install: no Forgerie, no account for agents, no snapshots and no copies yet. They come back with
      # docs/design/fuji.md (branch design/fuji). The subvolumes for them are there, empty.
      # No balance by itself: only the look, which still fails and so reports when the metadata has little room.
      systemd.services.btrfs-room.serviceConfig.ExecStart =
        lib.mkForce "${pkgs.python3}/bin/python3 ${../storage/health/btrfs-room.py} --state /var/lib/btrfs-room";
    };
  };
}
