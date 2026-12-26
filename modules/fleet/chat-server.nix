# The chat server: the machine where Forgerie and its agents run.
#
# The agents have an account of their own, `simonwjackson`, not `simon`:
#   - `simon` is in wheel, which makes him root by password and by the Nix
#     daemon. The agents' account is in neither group and has no password, so
#     what they delete by mistake is in a snapshot that they cannot touch.
#   - Its home is /home/simonwjackson, as on Zao, so every path that a chat,
#     a worktree or a setting has stored is right here too.
#
# What this does not hold against: the agents may log in to Zao, and from
# there an agent that wants to can become root here. The snapshots protect
# against accidents.
#
# Forgerie itself is no part of this file: its own scripts install it as a
# user service. Linger starts that one at boot.
{ config, ... }:
let
  flake = config;
in
{
  nixos.modules.chat-server =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      user = "simonwjackson";
    in
    {
      users.users.${user} = {
        isNormalUser = true;
        uid = 1001;
        description = "Simon's agents";
        # The fleet's GitHub sign-in (modules/fleet/access/github.nix).
        extraGroups = [ "github" ];
        openssh.authorizedKeys.keys = [ flake.mountainous.sshKey ];
        linger = true;
      };

      # /tmp on the disk: agents fill it with builds and pictures, and as a
      # tmpfs it took 5 of 23 GB of memory (2026-12-26). It is outside /home,
      # so no snapshot has it, and it is emptied at boot.
      #
      # A switch must never stop or restart tmp.mount: that stops every service
      # with a private /tmp too, D-Bus first, and the switch dies half way. So
      # it is a mount unit, which can say so, and a change waits for a boot.
      boot.tmp.useTmpfs = lib.mkForce false;
      boot.tmp.cleanOnBoot = true;
      system.activationScripts.tmpOnDisk = "install -d -m 1777 /permafrost/tmp";
      systemd.mounts = [
        {
          what = "/permafrost/tmp";
          where = "/tmp";
          type = "none";
          options = "bind,nosuid,nodev";
          wantedBy = [ "local-fs.target" ];
          unitConfig."X-RestartIfChanged" = false;
        }
      ];

      # The agents' servers and Forgerie, for Simon's devices, as on Zao. The
      # address on the internet stays closed.
      networking.firewall.interfaces.tailscale0.allowedTCPPortRanges = [
        {
          from = 1024;
          to = 65535;
        }
      ];

      # The store keeps old ARM results (keep-store), but never at the cost of
      # the chats' disk: Nix collects by itself below 15 GiB.
      nix.settings.min-free = 15 * 1024 * 1024 * 1024;
      nix.settings.max-free = 30 * 1024 * 1024 * 1024;

      # npm packages bring programs that are not linked for NixOS.
      programs.nix-ld.enable = true;

      environment.systemPackages = [
        pkgs.bun
        pkgs.chromium
        pkgs.direnv
        pkgs.fd
        pkgs.file
        pkgs.gitleaks
        pkgs.lsof
        pkgs.nodejs
        pkgs.python3
        pkgs.ripgrep
        pkgs.sqlite
        pkgs.tree
        pkgs.unzip
      ];

      systemd.tmpfiles.rules = [
        # Checkouts of the `gh` skill hold work that is not pushed yet, and a
        # cache is in no snapshot. So ~/.cache/clones only points at them.
        "d /home/${user}/.local 0755 ${user} users -"
        "d /home/${user}/.local/share 0755 ${user} users -"
        "d /home/${user}/.local/share/clones 0755 ${user} users -"
        "L /home/${user}/.cache/clones - ${user} users - /home/${user}/.local/share/clones"
      ];

      mountainous.features.home-snapshots = {
        outside.${user} = [
          ".bun"
          ".cache"
          ".cargo"
          ".npm"
          ".npm-global"
          ".rustup"
        ];
        builds.${user} = [
          "build"
          "code"
          ".local/share/forgerie-rs/workspaces"
          ".local/share/forgerie-rs/scratch"
        ];
      };
    };
}
