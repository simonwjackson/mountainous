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
  # The store of the 15-minute copies: an account and a repository of its own on the same machine.
  workAccount = "home-copy-work";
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
      # The 15-minute copy over the real way: ssh, the key's fixed command, rclone's append-only server.
      checks.home-copy-ssh = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/home-copy-ssh.nix {
          inherit lib pkgs;
          backups = backups lib;
        }
      );
      # Both scripts against a real restic store.
      checks.home-copy-scripts =
        pkgs.runCommand "home-copy-scripts"
          {
            nativeBuildInputs = [
              (import ./_lib/restic-record-path.nix pkgs)
              pkgs.jq
              pkgs.git
              pkgs.util-linux
            ];
            RUN = ./home-copy-run.sh;
            WORKRUN = ./home-copy-work.sh;
            PATIENT = (backups lib).patient pkgs;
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
      workWay = (backups lib).appendOnly {
        inherit hostKeyAlias;
        account = workAccount;
        inherit (cfg) store;
        hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
      };
      resticWork = pkgs.writeShellApplication {
        name = "restic-work";
        runtimeInputs = [
          pkgs.openssh
          (import ./_lib/restic-record-path.nix pkgs)
        ];
        text = ''
          export RESTIC_CACHE_DIR=/permafrost/cache/restic-work
          exec ${(backups lib).patient pkgs} restic -r rclone: -o ${lib.escapeShellArg workWay} \
            --password-file ${password} "$@"
        '';
      };
      restic = pkgs.writeShellApplication {
        name = "restic-home";
        runtimeInputs = [
          pkgs.openssh
          pkgs.restic
        ];
        text = ''
          export RESTIC_CACHE_DIR=/permafrost/cache/restic-home
          exec ${(backups lib).patient pkgs} restic -r rclone: -o ${lib.escapeShellArg way} \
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
      options.mountainous.features.home-copy.madeAgain = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "node_modules"
          "target"
        ];
        description = "Subvolumes inside /home that are no loss: a folder's name, or a path below /home. Any other that is in no copy fails the night.";
      };
      options.mountainous.features.home-copy.work = {
        folder = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "/home/.+[^/]");
          default = null;
          description = "Folder with the work copies of the chats, CHAT/COPY below it: what is in no commit there is copied every 15 minutes. null: not.";
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "simonwjackson";
          description = "Whose they are; git lists as this account.";
        };
        limitMiB = lib.mkOption {
          type = lib.types.ints.positive;
          default = 50;
          description = "A bigger file waits for the nightly copy.";
        };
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
        environment.systemPackages = [ restic ] ++ lib.optional (cfg.work.folder != null) resticWork;
        systemd.services.home-copy = {
          description = "Copy /home, encrypted, to ${cfg.store}";
          # A switch would stop a copy and wait for the next one to end, up to 8 hours.
          restartIfChanged = false;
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
            # What home-snapshots makes a subvolume by itself is a cache.
            MADE_AGAIN = lib.concatStringsSep "\n" (
              cfg.madeAgain
              ++ map (lib.removePrefix "/home/") cfg.leftOut
              ++ lib.concatLists (
                lib.mapAttrsToList (
                  user: map (path: "${user}/${path}")
                ) config.mountainous.features.home-snapshots.outside
              )
            );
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
            Slice = "copies.slice";
            IOSchedulingClass = "idle";
            MemoryHigh = "2G";
            TimeoutStartSec = "8h";
            Restart = "on-failure";
            RestartSec = "20min";
            # Not whole, or not sound: the version is written, and a second one of the same night is in the way of thinning.
            RestartPreventExitStatus = "3 4 5 6";
          };
          unitConfig = {
            StartLimitBurst = 4;
            StartLimitIntervalSec = "12h";
          };
        };
        systemd.services.home-copy-work = lib.mkIf (cfg.work.folder != null) {
          description = "Copy what is in no commit in the work copies, encrypted, to ${cfg.store}";
          restartIfChanged = false;
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          unitConfig.RequiresMountsFor = [ cfg.work.folder ];
          path = [
            resticWork
            pkgs.coreutils
            pkgs.findutils
            pkgs.git
            pkgs.util-linux
          ];
          environment = {
            WORK = cfg.work.folder;
            NAME = config.networking.hostName;
            LIMIT = toString (cfg.work.limitMiB * 1024 * 1024);
            STAMP = "/run/home-copy-work";
            AS = "setpriv --reuid=${cfg.work.user} --regid=${
              config.users.users.${cfg.work.user}.group
            } --clear-groups";
          };
          script = builtins.readFile ./home-copy-work.sh;
          serviceConfig = {
            Type = "oneshot";
            # No weight below the others': it has to be done before the next one (Fuji, 2026-12-29: it was not).
            MemoryHigh = "1G";
            CPUWeight = 400;
            IOWeight = 400;
            TimeoutStartSec = "14min";
          };
        };
        systemd.timers.home-copy-work = lib.mkIf (cfg.work.folder != null) {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:10/15";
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
      work =
        (self.nixosConfigurations.${cfg.client}.config.mountainous.features.home-copy.work.folder or null)
        != null
        || lib.any (a: a.uncommitted) (
          lib.attrValues (self.nixosConfigurations.${cfg.client}.config.mountainous.areas or { })
        );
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
        # An alarm of its own: 3 hours without a version. The nightly one keeps its 36 hours, and these versions do not count for it.
        # Only when the client makes them: else it would alarm from the first hour.
        (lib.mkIf work (
          (backups lib).store {
            account = workAccount;
            inherit (cfg) client;
            appendOnly = true;
            title = "uncommitted work";
            clientKey = fleet.hostKeys.${cfg.client};
            unit = "home-copy-work";
            hours = 3;
            onCalendar = "*:40";
            notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
          } args
        ))
        (lib.mkIf work {
          # Thins out the 15-minute versions: here and by hand too. All of 2 days one an hour, then one a day for 30 days; older work is in
          # the nightly versions.
          environment.systemPackages = [
            (pkgs.writeShellApplication {
              name = "home-copy-work-thin";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.jq
                pkgs.restic
              ];
              text = ''
                export REPO=/var/lib/${workAccount}/repo OWNER=${workAccount} TAG=work KEEP="--keep-within-hourly 2d --keep-within-daily 30d"
                exec bash -eu ${./home-copy-thin.sh} --doubles-seen "$@"
              '';
            })
          ];
        })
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
