# A daily copy of /home to another machine, encrypted, with every version kept
# (_lib/backup-store.nix, `appendOnly`). It holds when the disk with the
# snapshots (modules/storage/home-snapshots) is gone.
#
# It is no mirror: a file deleted here stays in the versions there, and this
# host, root included, can add a version and never change or delete one. So
# nothing thins the versions out by itself; docs/operations/home-copy.md has
# the command.
#
# It reads the newest snapshot, so all files are of one moment. What is a
# subvolume of its own inside /home (caches, node_modules, target) is not in a
# snapshot and so not in the copy, except what `inner` names: file systems that
# are mounted below /home. Each of those has to stand in `inner` or in
# `leftOut`; else the build fails, so that none is forgotten without a word.
#
# `store` is the one name to change for another machine; that one needs the
# home-copy-store layer.
#
# The password is in secrets/hosts/<host>.yaml, home-copy-password. The store
# never gets it. Simon's master key opens that file too, so the copy can be
# read when this host is gone. Restore: docs/operations/home-copy.md.
{ config, self, ... }:
let
  fleet = config.fleet;
  backups = lib: import ./_lib/backup-store.nix { inherit lib; };
  account = "home-copy";
  hostKeyAlias = "home-copy-store";
  snapshots = "/permafrost/snapshots";
in
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.home-copy =
        let
          problems = lib.concatLists (
            lib.mapAttrsToList (
              host: _:
              let
                c = self.nixosConfigurations.${host}.config;
                name = c.mountainous.features.home-copy.store;
              in
              lib.optional (name == host) "${host}: the copy stays on the machine it protects"
              ++ lib.optional (!(c.systemd.services ? home-snapshots)) "${host}: there is no snapshot to copy"
              ++ (backups lib).problems {
                inherit account host;
                appendOnly = true;
                store = self.nixosConfigurations.${name}.config;
                senderKey = fleet.hostKeys.${host};
              }
            ) (lib.filterAttrs (_: h: lib.elem "home-copy" h.layers) config.nixos.hosts)
          );
        in
        if problems == [ ] then
          pkgs.runCommand "home-copy" { } "touch $out"
        else
          throw "home-copy:\n  ${lib.concatStringsSep "\n  " problems}";
      # Both scripts against a real restic store.
      checks.home-copy-scripts =
        pkgs.runCommand "home-copy-scripts"
          {
            nativeBuildInputs = [
              pkgs.restic
              pkgs.jq
            ];
            RUN = ./home-copy-run.sh;
            THIN = ./home-copy-thin.sh;
          }
          ''
            bash ${./_tests/home-copy.sh} && touch $out
          '';
    };

  nixos.modules.home-copy =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.home-copy;
      password = config.sops.secrets.home-copy-password.path;
      way = (backups lib).appendOnly {
        inherit account hostKeyAlias;
        inherit (cfg) store;
        hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
      };
      # restic with this repository and password: `restic-home snapshots`.
      restic = pkgs.writeShellApplication {
        name = "restic-home";
        runtimeInputs = [
          pkgs.openssh
          pkgs.restic
        ];
        text = ''
          export RESTIC_CACHE_DIR=/permafrost/cache/restic-home
          exec restic -r rclone: -o ${lib.escapeShellArg way} \
            --password-file ${password} "$@"
        '';
      };
    in
    {
      options.mountainous.features.home-copy.store = lib.mkOption {
        type = lib.types.str;
        default = "aka";
        description = "Host that keeps the copy; it needs the home-copy-store layer.";
      };

      options.mountainous.features.home-copy.inner = lib.mkOption {
        type = lib.types.listOf (lib.types.strMatching "/home/.+[^/]");
        default = [ ];
        description = "Subvolumes mounted below /home that belong in the copy.";
      };
      options.mountainous.features.home-copy.leftOut = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Subvolumes mounted below /home that are no loss, such as caches.";
      };

      config = {
        assertions =
          map
            (one: {
              assertion = lib.elem one (cfg.inner ++ cfg.leftOut);
              message = "home-copy: ${one} is a file system of its own, and no snapshot of /home holds it: name it in inner or in leftOut";
            })
            (lib.filter (lib.hasPrefix "/home/") (map (f: f.mountPoint) (lib.attrValues config.fileSystems)));
        sops.secrets.home-copy-password = {
          sopsFile = ../../../secrets/hosts/${config.networking.hostName}.yaml;
          mode = "0400";
        };
        programs.ssh.knownHosts.${hostKeyAlias}.publicKey = fleet.hostKeys.${cfg.store};
        environment.systemPackages = [ restic ];
        systemd.services.home-copy = {
          description = "Copy /home, encrypted, to ${cfg.store}";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          path = [
            restic
            pkgs.coreutils
            pkgs.findutils
            pkgs.btrfs-progs
            pkgs.util-linux
          ];
          environment = {
            INNER = lib.concatStringsSep "\n" cfg.inner;
            SNAPSHOTS = snapshots;
            # Not /var/lib: that is in memory here, and the count would begin anew after every restart.
            STATE = "/permafrost/state/home-copy";
            NAME = config.networking.hostName;
          };
          script = builtins.readFile ./home-copy-run.sh;
          serviceConfig = {
            Type = "oneshot";
            Nice = 19;
            # The tree of the copy is this unit's own; nobody else sees it, and it goes with the unit.
            PrivateMounts = true;
            CPUWeight = 5;
            IOSchedulingClass = "idle";
            MemoryHigh = "2G";
            TimeoutStartSec = "8h";
            Restart = "on-failure";
            RestartSec = "20min";
            # Not whole, or not sound: the version is written, and a second one of the same night is in the way of thinning.
            RestartPreventExitStatus = "3 4 5";
          };
          unitConfig = {
            StartLimitBurst = 4;
            StartLimitIntervalSec = "12h";
          };
        };
        systemd.timers.home-copy = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            # Three in the morning in Denver, a few minutes after a snapshot.
            OnCalendar = "10:05";
            Persistent = true;
          };
        };
      };
    };

  # The machine that keeps the copy. It sees only encrypted data.
  nixos.modules.home-copy-store =
    {
      config,
      lib,
      pkgs,
      ...
    }@args:
    let
      cfg = config.mountainous.features.home-copy-store;
    in
    {
      options.mountainous.features.home-copy-store.client = lib.mkOption {
        type = lib.types.str;
        default = "fuji";
        description = "The host that may store its copy here.";
      };

      config = lib.mkMerge [
        ((backups lib).store {
          inherit account;
          inherit (cfg) client;
          appendOnly = true;
          title = "home";
          clientKey = fleet.hostKeys.${cfg.client};
          unit = "home-copy";
          hours = 36;
          # Morning in Denver.
          onCalendar = "15:20";
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        } args)
        {
          # Thins out the old versions: only here, only by hand, and it looks first.
          environment.systemPackages = [
            (pkgs.writeShellApplication {
              name = "home-copy-thin";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.jq
                pkgs.restic
              ];
              runtimeEnv = {
                REPO = "/var/lib/${account}/repo";
                OWNER = account;
              };
              text = builtins.readFile ./home-copy-thin.sh;
            })
          ];
        }
      ];
    };
}
