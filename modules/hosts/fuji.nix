# Oracle Cloud Ampere A1 VM (aarch64), on the permafrost layer: the chat
# server, where Forgerie and its agents run. It builds
# nothing since 2026-12-25 (Simon: "Fuji stops being a builder now"); until
# then it was the fleet's main ARM builder. See docs/plans/fuji-permafrost.md.
{ inputs, ... }:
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
      "forgerie"
      "forgerie-back"
      "forgerie-falls"
      "forgerie-install"
      "forgerie-launch-settings"
      "forgerie-library"
      "areas"
      "areas-secrets"
      "commits-copy"
      "user-manager"
      "rsync-guard"
      "share-files"
      # Who runs the password vault: a vote, a stand-in, and a try-out with made-up logins.
      "vault-voter"
      "vault-stand-in"
      "vault-test"
    ];
    module = { lib, pkgs, ... }: {
      # The Oracle boot volume, by WWN.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-360dcd7caf93c46798175207d39b51cf7";
      mountainous.permafrost.layout = ../../disks/fuji.nix;
      boot.kernelPackages = (import kernels { system = "aarch64-linux"; }).linuxPackages_6_18;

      # docs/design/fuji-stage-1.md. What an account deletes is in the snapshots; what a lost disk takes is on aka.
      mountainous.areas = {
        chats = {
          path = "/var/lib/forgerie";
          owner = "forgerie";
          snapshots = { };
          copy = "often";
          needs = [
            ".chat-store"
            "server.sqlite"
          ];
        };
        work = {
          path = "/var/lib/forgerie/workspaces";
          owner = "forgerie";
          copy = "night";
          uncommitted = true;
          # Edited in place: the main checkouts, and the worktrees inside them.
          uncommittedAlso = [
            "/var/lib/agents/code/github/simonwjackson/pyxis"
            "/var/lib/agents/code/github/simonwjackson/wayfare"
          ];
        };
        agents = {
          path = "/var/lib/agents";
          owner = "forgerie";
          mode = "0700";
          snapshots.every = 60;
          copy = "night";
        };
        code = {
          path = "/var/lib/agents/code";
          owner = "forgerie";
          snapshots.every = 60;
          copy = "night";
        };
        # Agents work in here too: research, and clones with branches of their own. What a tool fills again carries the cache mark, and the copy leaves
        # it out by that.
        cache = {
          path = "/var/lib/agents/.cache";
          owner = "forgerie";
          copy = "night";
        };
      };
      mountainous.features.commits-copy = {
        roots = [
          "/var/lib/forgerie/workspaces"
          "/var/lib/agents"
        ];
        # Nix's own clones of flake inputs.
        fromElsewhere = [ "/var/lib/agents/.cache/nix" ];
        user = "forgerie";
        key = "/var/lib/agents/.ssh/forgerie-agent";
      };
      systemd.tmpfiles.rules = [
        "f /var/lib/agents/.cache/nix/CACHEDIR.TAG 0644 forgerie users - Signature: 8a477f597d28d172789f06886806bc55"
        # Forgerie's checkouts for the checks of a landing: made again at the next one.
        "d /var/lib/forgerie/landing-checkouts 0755 forgerie users -"
        "f /var/lib/forgerie/landing-checkouts/CACHEDIR.TAG 0644 forgerie users - Signature: 8a477f597d28d172789f06886806bc55"
      ];
      mountainous.storeRoom = {
        oldStartBytes = 45 * 1000 * 1000 * 1000;
        youngStartBytes = 20 * 1024 * 1024 * 1024;
      };
      # store-room's marks and what it knows of the lock files, for 14 days. / is in memory.
      environment.persistence."/permafrost".directories = [
        "/var/lib/store-room"
        "/var/lib/commits-copy"
        "/var/lib/share-files"
        "/var/lib/forgerie-egress"
      ];
      # 4:40 AM in Denver, after the copies of the night. Trial of 2027-01-01 in share.py.
      mountainous.shareFiles = {
        folders = [ "/var/lib/forgerie/workspaces" ];
        user = "forgerie";
        onCalendar = "11:40 UTC";
        ask = "127.0.0.1:4410";
        notWith = [ "home-copy.service" ];
        # The lock of forgerie-away-regular's run.
        notBeside = "/var/lib/agents/.local/state/forgerie-away-regular.ran.lock";
      };
      # Built on x86_64, never in emulation.
      mountainous.forgerie.egressInterface = "enp0s6";
      mountainous.forgerie.package = inputs.forgerie-rs.cross.aarch64-linux.server;
      mountainous.forgerie.runner = inputs.forgerie-rs.cross.aarch64-linux.runner;
      mountainous.forgerie.commit = inputs.forgerie-rs.rev;
      mountainous.forgerie.back = inputs.forgerie-rs.cross.aarch64-linux.back;
      mountainous.forgerie.launch = inputs.forgerie-rs.cross.aarch64-linux.launch;
      # The launcher of 949162439 says it cannot read what this one keeps, for the sake of portable build machines: fuji is none. Tried on
      # 2027-01-01 with fuji's settings: each of the two took over the other's runs, and listed, released and ended them.
      mountainous.forgerie.mayGoBack.launcher.kept = [
        9
        10
      ];
      # New versions of Forgerie go in by themselves, day and night (Simon, 2026-12-30). `forgerie-install off` stops it at once, without a switch.
      mountainous.forgerieInstall.enable = true;
      mountainous.forgerie.listen = [
        "127.0.0.1:4410"
        # `tailscale ip -4`
        "100.69.49.119:4410"
      ];

      # The system's log: 1 GB at most, else it grows to 4 GB (Simon, 2027-01-01, ask-1205).
      services.journald.settings.Journal.SystemMaxUse = "1G";

      # No balance by itself: only the look, which still fails and so reports when the metadata has little room.
      systemd.services.btrfs-room.serviceConfig.ExecStart =
        lib.mkForce "${pkgs.python3}/bin/python3 ${../storage/health/btrfs-room.py} --state /var/lib/btrfs-room";
    };
  };
}
