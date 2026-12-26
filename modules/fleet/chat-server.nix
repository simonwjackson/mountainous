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
      # The base layer's tmp.mount stays as it is, and the folder on the disk is
      # mounted over it. Another tmp.mount would make the switch stop the old
      # one, and with it every service that has a private /tmp: D-Bus first,
      # so that the switch died half way (2026-12-26).
      boot.tmp.cleanOnBoot = true;
      systemd.services.tmp-on-disk = {
        description = "Mount a folder on the disk over /tmp";
        wantedBy = [ "local-fs.target" ];
        before = [
          "local-fs.target"
          "systemd-tmpfiles-setup.service"
        ];
        after = [ "tmp.mount" ];
        requires = [ "tmp.mount" ];
        unitConfig = {
          DefaultDependencies = false;
          RequiresMountsFor = [ "/permafrost" ];
        };
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [
          pkgs.coreutils
          pkgs.util-linux
        ];
        script = ''
          install -d -m 1777 /permafrost/tmp
          case $(findmnt -n -o SOURCE --mountpoint /tmp | tail -n 1) in
            */tmp\]) ;;
            *) mount --bind -o nosuid,nodev /permafrost/tmp /tmp ;;
          esac
        '';
      };

      # The agents' servers and Forgerie, for Simon's devices, as on Zao. The
      # address on the internet stays closed.
      networking.firewall.interfaces.tailscale0.allowedTCPPortRanges = [
        {
          from = 1024;
          to = 65535;
        }
      ];

      # What an agent builds is built elsewhere, and only its result comes here.
      mountainous.buildsThere.users = [ user ];

      # The Nix store gives way before the snapshots of /home do: these go
      # early below `minFreeGiB` (modules/fleet/store-room).
      mountainous.storeRoom.floorGiB = config.mountainous.features.home-snapshots.minFreeGiB;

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

      mountainous.features.home-snapshots = {
        outside.${user} = [
          ".bun"
          # Not ~/.cache whole: agents keep checkouts, research and other work
          # in it. Only what a program fills again by itself.
          ".cache/bun"
          ".cache/chromium"
          ".cache/direnv"
          ".cache/go-build"
          ".cache/huggingface"
          ".cache/ms-playwright"
          ".cache/nix"
          ".cache/node-gyp"
          ".cache/pip"
          ".cache/pnpm"
          ".cache/puppeteer"
          ".cache/rust-script"
          ".cache/sccache"
          ".cache/typescript"
          ".cache/uv"
          ".cache/yarn"
          ".cache/zig"
          ".cargo"
          ".npm"
          ".npm-global"
          ".rustup"
        ];
        builds.${user} = [
          ".cache"
          "build"
          "code"
          ".local/share/forgerie-rs/workspaces"
          ".local/share/forgerie-rs/scratch"
        ];
      };
    };
}
