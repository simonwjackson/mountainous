# Areas: places with data of their own, each a btrfs subvolume (disks/), with an owner, snapshots on the machine and copies on another one.
#
#   mountainous.areas.chats = { path = "/var/lib/forgerie"; owner = "forgerie"; snapshots = { }; copy = "often"; };
#
# Snapshots: inner.sh of home-snapshots; `home-restore PATH [TIME]` brings something back.
# Copies: restic, encrypted, to `store` (layer areas-store there), into stores that this host can only add to.
#   often  every 3 minutes, a store of its own, and at night with the rest
#   night  once a day, 10:05 UTC
#   uncommitted: what is in no commit in the work copies below it, every 15 minutes (home-copy-work.sh)
# The store reports when the newest `often` copy is older than 10 minutes. A run that fails here is a failed unit, and Beszel reports
# that. So one of the two speaks when the other machine is gone.
# The 3-minute store is not thinned yet: thinning locks it, and then no copy gets in. So restic's cache here would keep the folder lists of
# every version, 3 to 5 GB more a day; copy.sh takes the old ones out (CACHE_MINUTES).
{ config, self, ... }:
let
  fleet = config.fleet;
  backups = lib: import ../backup/_lib/backup-store.nix { inherit lib; };
  accounts = {
    often = "areas-often";
    night = "home-copy";
    work = "home-copy-work";
  };
  snapshots = "/permafrost/snapshots";
  cacheOf = name: "/permafrost/cache/restic-${name}";

  layer =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;
      cfg = config.mountainous.areas;
      set = config.mountainous.areasCopy;
      pick = f: lib.filterAttrs (_: f) cfg;
      snapped = pick (a: a.snapshots != null);
      often = pick (a: a.copy == "often");
      night = pick (a: a.copy != null);
      work = pick (a: a.uncommitted);
      lines = lib.mapAttrsToList (n: a: "${n} ${a.path}");
      needing = lib.mapAttrsToList (
        n: a:
        lib.concatStringsSep " " (
          [
            n
            a.path
          ]
          ++ a.needs
        )
      );
      restic =
        name: account: program:
        pkgs.writeShellApplication {
          name = "restic-${name}";
          runtimeInputs = [
            pkgs.openssh
            program
          ];
          text = ''
            export RESTIC_CACHE_DIR=${cacheOf name}
            exec ${(backups lib).patient pkgs} restic -r rclone: -o ${
              lib.escapeShellArg (
                (backups lib).appendOnly {
                  inherit account;
                  inherit (set) store;
                  hostKeyAlias = "areas-store";
                  hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
                }
              )
            } --password-file ${set.passwordFile} "$@"
          '';
        };
      tools = {
        often = restic "areas-often" accounts.often pkgs.restic;
        night = restic "areas-night" accounts.night pkgs.restic;
        work = restic "work" accounts.work (import ../backup/_lib/restic-record-path.nix pkgs);
      };
      script =
        name: file: runtimeInputs:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            pkgs.btrfs-progs
            pkgs.coreutils
            pkgs.findutils
            pkgs.gawk
            pkgs.util-linux
          ]
          ++ runtimeInputs;
          text = builtins.readFile file;
        };
      inner = script "areas-snapshots" ../home-snapshots/_scripts/inner.sh [ ];
      restore = script "home-restore-run" ../home-snapshots/_scripts/restore.sh [ ];
      copy =
        mode: which: more:
        lib.mkIf (which != { }) (
          lib.recursiveUpdate {
            description = "Copy areas, encrypted, to ${set.store} (${mode})";
            # A switch would stop a copy and wait for the next one to end, at night up to 8 hours.
            restartIfChanged = false;
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "tailscaled.service"
            ];
            unitConfig.RequiresMountsFor = [ "/permafrost" ] ++ lib.mapAttrsToList (_: a: a.path) which;
            environment = {
              SNAPSHOTS = snapshots;
              STATE = "/permafrost/state/areas";
              HOST = config.networking.hostName;
              LATE = "480";
            };
            script = ''
              ${lib.getExe (script "areas-copy" ./copy.sh [ tools.${mode} ])} ${mode} <<'LINES'
              ${lib.concatStringsSep "\n" (needing which)}
              LINES
            '';
            serviceConfig = {
              Type = "oneshot";
              PrivateMounts = true;
              MemoryHigh = "2G";
              MemoryMax = "4G";
              MemorySwapMax = "1G";
              Nice = 10;
            };
          } more
        );
    in
    {
      options.mountainous.areas = mkOption {
        default = { };
        description = "Places with data of their own, each its own btrfs subvolume.";
        type = types.attrsOf (
          types.submodule {
            options = {
              path = mkOption {
                type = types.strMatching "/[^ ]+[^/ ]";
                description = "Where it is mounted.";
              };
              owner = mkOption { type = types.str; };
              group = mkOption {
                type = types.str;
                default = "users";
              };
              mode = mkOption {
                type = types.str;
                default = "0750";
              };
              snapshots = mkOption {
                default = null;
                description = "Snapshots on this machine; null: none.";
                type = types.nullOr (
                  types.submodule {
                    options = {
                      every = mkOption {
                        type = types.ints.positive;
                        default = 15;
                        description = "Minutes between two, in steps of 15.";
                      };
                      all = mkOption {
                        type = types.ints.positive;
                        default = 3;
                        description = "Hours for which every one stays.";
                      };
                      hourly = mkOption {
                        type = types.ints.positive;
                        default = 48;
                        description = "Hours for which the first of each hour stays.";
                      };
                    };
                  }
                );
              };
              copy = mkOption {
                type = types.nullOr (
                  types.enum [
                    "often"
                    "night"
                  ]
                );
                default = null;
              };
              needs = mkOption {
                type = types.listOf types.str;
                default = [ ];
                example = [ "server.sqlite" ];
                description = "Files without which this is not the whole thing: then nothing is copied, and that is an error.";
              };
              uncommitted = mkOption {
                type = types.bool;
                default = false;
                description = "It holds work copies, CHAT/COPY: what is in no commit there goes to the store every 15 minutes.";
              };
              uncommittedAlso = mkOption {
                type = types.listOf (types.strMatching "/[^\n]+");
                default = [ ];
                description = "With `uncommitted`: folders elsewhere with repositories of the same owner, and their worktrees, whose uncommitted work goes along.";
              };
            };
          }
        );
      };
      options.mountainous.areasCopy = {
        store = mkOption {
          type = types.str;
          default = "aka";
        };
        passwordFile = mkOption {
          type = types.str;
          default = config.sops.secrets.home-copy-password.path;
          defaultText = "the host's home-copy-password";
        };
        tell = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Command that takes a word to the store: whether a run could look at all of the uncommitted work.";
        };
        storeKey = mkOption {
          type = types.str;
          default = fleet.hostKeys.${set.store};
          defaultText = "the store's host key";
        };
      };

      config = lib.mkIf (cfg != { }) {
        assertions = lib.mapAttrsToList (n: a: {
          assertion = (config.fileSystems.${a.path}.fsType or null) == "btrfs";
          message = "areas.${n}: ${a.path} has to be a btrfs subvolume, mounted by itself.";
        }) cfg;
        programs.ssh.knownHosts.areas-store.publicKey = set.storeKey;
        # A new subvolume is root's. Not by tmpfiles: it refuses a folder of root's inside one of an account's, and leaves it as it is.
        systemd.services.areas-owner = {
          description = "Give each area to its owner";
          wantedBy = [ "multi-user.target" ];
          before = [ "systemd-user-sessions.service" ];
          unitConfig.RequiresMountsFor = lib.mapAttrsToList (_: a: a.path) cfg;
          path = [ pkgs.util-linux ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = lib.concatStrings (
            lib.mapAttrsToList (_: a: ''
              mountpoint -q ${a.path} && chown ${a.owner}:${a.group} ${a.path} && chmod ${a.mode} ${a.path}
            '') cfg
          );
        };
        environment.systemPackages = lib.attrValues tools ++ [
          pkgs.restic
          (pkgs.writeShellScriptBin "home-restore" ''
            export SNAPSHOTS_OF=${lib.escapeShellArg (lib.concatStringsSep "\n" (lines snapped))}
            exec ${lib.getExe restore} "$@"
          '')
        ];
        users.motd = ''

          Something deleted? Snapshots of ${
            lib.concatMapStringsSep ", " (a: a.path) (lib.attrValues snapped)
          }. As root:
            home-restore PATH          the times that have it
            home-restore PATH TIME     back as it was then; overwrites nothing
          The copies on ${set.store}: restic-areas-often snapshots, restic-areas-night snapshots.

        '';

        systemd.services.areas-snapshots = lib.mkIf (snapped != { }) {
          description = "Snapshot the areas, and keep room on the disk";
          unitConfig.RequiresMountsFor = [ "/permafrost" ] ++ lib.mapAttrsToList (_: a: a.path) snapped;
          path = [
            pkgs.btrfs-progs
            pkgs.util-linux
          ];
          script = ''
            [ -e ${snapshots} ] || btrfs subvolume create ${snapshots}
            chown root:root ${snapshots}; chmod 0700 ${snapshots}
            # A restore that runs holds the lock, and then nothing is deleted; the next look is in 15 minutes.
            exec 9>/run/lock/home-restore.lock
            flock --exclusive --nonblock 9 || { echo "a restore runs: not now"; exit 0; }
            ${lib.getExe inner} ${snapshots} ${toString (4 * 1024 * 1024 * 1024)} ${
              toString (15 * 1024 * 1024 * 1024)
            } <<'LINES'
            ${lib.concatStringsSep "\n" (
              lib.mapAttrsToList (
                n: a:
                "${n} ${a.path} ${toString a.snapshots.every} ${toString a.snapshots.all} ${toString a.snapshots.hourly}"
              ) snapped
            )}
            LINES
          '';
          serviceConfig = {
            Type = "oneshot";
            Nice = 10;
            TimeoutStartSec = "10min";
          };
        };
        systemd.timers.areas-snapshots = lib.mkIf (snapped != { }) {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:00/15";
        };

        systemd.services.areas-often = copy "often" often {
          environment = {
            CACHE = cacheOf "areas-often";
            CACHE_MINUTES = "360";
          };
          serviceConfig.TimeoutStartSec = "15min";
        };
        systemd.timers.areas-often = lib.mkIf (often != { }) {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*:0/3";
            AccuracySec = "1s";
          };
        };
        # The name that the store's alarm tells.
        systemd.services.home-copy = copy "night" night {
          serviceConfig = {
            Nice = 19;
            Slice = "copies.slice";
            IOSchedulingClass = "idle";
            TimeoutStartSec = "8h";
          };
        };
        systemd.timers.home-copy = lib.mkIf (night != { }) {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "10:05";
            Persistent = true;
          };
        };
        systemd.services.home-copy-work = lib.mkIf (work != { }) (
          let
            one = lib.head (lib.attrValues work);
          in
          {
            description = "Copy what is in no commit in the work copies, encrypted, to ${set.store}";
            restartIfChanged = false;
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "tailscaled.service"
            ];
            unitConfig.RequiresMountsFor = [ one.path ] ++ one.uncommittedAlso;
            path = [
              tools.work
              pkgs.coreutils
              pkgs.findutils
              pkgs.git
              pkgs.openssh
              pkgs.util-linux
            ];
            environment = {
              TELL = lib.mkIf (set.tell != null) set.tell;
              WORK = one.path;
              ALSO = lib.concatStringsSep "\n" one.uncommittedAlso;
              NAME = config.networking.hostName;
              LIMIT = toString (50 * 1024 * 1024);
              STAMP = "/run/home-copy-work";
              AS = "setpriv --reuid=${one.owner} --regid=${one.group} --clear-groups";
            };
            script = builtins.readFile ../backup/home-copy-work.sh;
            serviceConfig = {
              Type = "oneshot";
              # The only copy of this work goes before what the agents compute.
              Slice = "urgent.slice";
              MemoryHigh = "2G";
              MemoryMax = "4G";
              MemorySwapMax = "1G";
              CPUWeight = 400;
              IOWeight = 400;
              TimeoutStartSec = "14min";
            };
          }
        );
        systemd.timers.home-copy-work = lib.mkIf (work != { }) {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:10/15";
        };
      };
    };
in
{
  nixos.modules.areas = {
    imports = [ layer ];
  };
  # Apart from the layer, so that the VM test needs no secrets.
  nixos.modules.areas-secrets =
    { config, ... }:
    {
      sops.secrets.home-copy-password = {
        sopsFile = ../../../secrets/hosts/${config.networking.hostName}.yaml;
        mode = "0400";
      };
    };

  # The store of the 3-minute copies, beside the nightly one (home-copy.nix), as soon as the client makes them.
  nixos.modules.home-copy-store =
    {
      config,
      lib,
      pkgs,
      ...
    }@args:
    let
      client = config.mountainous.features.home-copy-store.client;
      areas = self.nixosConfigurations.${client}.config.mountainous.areas or { };
    in
    lib.mkIf (lib.any (a: a.copy == "often") (lib.attrValues areas)) (
      (backups lib).store {
        inherit client;
        account = accounts.often;
        appendOnly = true;
        title = "chats";
        clientKey = fleet.hostKeys.${client};
        unit = "areas-often";
        minutes = 10;
        onCalendar = "*:0/2";
        notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
      } args
    );

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.areas = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/areas.nix {
          inherit lib pkgs layer;
          backups = backups lib;
          inherit accounts;
          forgerie = config.nixos.modules.forgerie;
        }
      );
    };
}
