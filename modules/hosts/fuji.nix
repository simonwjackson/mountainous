# Oracle Cloud Ampere A1 VM (aarch64), on the permafrost layer: the chat
# server, where Forgerie and its agents run (since 2026-12-26). It builds
# nothing since 2026-12-25 (Simon: "Fuji stops being a builder now"); until
# then it was the fleet's main ARM builder. See docs/plans/fuji-permafrost.md.
let
  home = "/home/simonwjackson";
  chats = "${home}/.local/share/forgerie-rs";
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
      # Forgerie's agents, in an account without root.
      "chat-server"
      "user-manager"
      # What they delete by mistake comes back from these two.
      "home-snapshots"
      "home-copy"
      "rsync-guard"
    ];
    module = {
      # The Oracle boot volume, by WWN.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-360dcd7caf93c46798175207d39b51cf7";
      mountainous.permafrost.layout = ../../disks/fuji.nix;
      boot.kernelPackages = (import kernels { system = "aarch64-linux"; }).linuxPackages_6_18;

      # Subvolumes of their own (disks/fuji.nix): no snapshot of /home holds them, so each is named here.
      mountainous.features.home-snapshots.inner = {
        chats = {
          path = chats;
          every = 15;
        };
        code = {
          path = "${home}/code";
          every = 60;
        };
      };
      mountainous.features.home-copy = {
        inner = [
          chats
          "${chats}/workspaces"
          "${home}/code"
        ];
        leftOut = [ "${home}/.cache" ];
        # Turning this on needs an order, all within 3 hours: aka's switch, `restic-work init` on fuji, fuji's first run. See
        # docs/operations/fuji-fresh-install.md.
        work.folder = "${chats}/workspaces";
      };
      # A new subvolume is root's, and so is each folder that systemd makes on the way to its mount.
      systemd.tmpfiles.rules =
        [ "d ${home} 0700 simonwjackson users -" ]
        ++ map (d: "d ${d} 0755 simonwjackson users -") [
          "${home}/.local"
          "${home}/.local/share"
          chats
          "${chats}/workspaces"
          "${home}/code"
          "${home}/.cache"
        ];
    };
  };
}
