# Korri's saves and settings: snapshots on the machine, and an encrypted copy on another one, so that no game's progress
# lives in one machine only. For a host whose root is a bcachefs pool; areas.nix does this for btrfs.
#
#   snapshots  every hour, all of `sources` in one moment, `keep` of them stay
#   copy       every 6 hours, the newest snapshot with restic, into a store on `store` to which this host can only add
#              (_lib/backup-store.nix)
#
# Each source is a subvolume, mounted by itself. A subvolume inside one (games, roms, cache: pool-copies.nix) is in no
# snapshot and so in no copy, and that is meant: those files can be had again. `exclude` leaves out Steam's games, which
# lie between the saves.
#
# The copy is prepared and off. One switch, `copy.enable` on the sender, turns on both ends: the store reads it from
# there. Before that, in this order: korri-saves-password in secrets/hosts/<host>.yaml, both hosts switched, and once by
# hand on the sender `restic-korri init`. The job never makes a store: a lost one would look like a good night.
# Restore and thinning: docs/operations/zao.md.
{ config, self, ... }:
let
  fleet = config.fleet;
  backups = lib: import ./_lib/backup-store.nix { inherit lib; };
  account = "korri-saves";
  hostKeyAlias = "korri-saves-store";
  snapshots = "/var/lib/korri-snapshots";
  # The host whose copy is on and goes to `store`. One store has one sender.
  sender =
    lib: store:
    lib.findFirst (
      host:
      let
        inherit (self.nixosConfigurations.${host}.config.mountainous.korriSaves) copy;
      in
      copy.enable && copy.store == store
    ) null (lib.attrNames (lib.filterAttrs (_: h: lib.elem "korri-saves" h.layers) config.nixos.hosts));

  layer =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkOption types;
      cfg = config.mountainous.korriSaves;
      restic = pkgs.writeShellApplication {
        name = "restic-korri";
        runtimeInputs = [
          pkgs.openssh
          pkgs.restic
        ];
        text = ''
          export RESTIC_CACHE_DIR=/var/cache/restic-korri
          exec restic -r rclone: -o ${
            lib.escapeShellArg (
              (backups lib).appendOnly {
                inherit account hostKeyAlias;
                inherit (cfg.copy) store;
                hostKey = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
              }
            )
          } --password-file ${cfg.copy.passwordFile} "$@"
        '';
      };
      run = pkgs.writeShellApplication {
        name = "korri-saves";
        runtimeInputs = [
          config.boot.bcachefs.package
          pkgs.coreutils
          pkgs.findutils
          pkgs.util-linux
        ]
        ++ lib.optional cfg.copy.enable restic;
        text = builtins.readFile ./korri-saves.sh;
      };
      environment = {
        SNAPSHOTS = snapshots;
        KEEP = toString cfg.keep;
        SOURCES = lib.concatStringsSep "\n" (
          lib.mapAttrsToList (name: path: "${name} ${path}") cfg.sources
        );
        EXCLUDE = lib.concatStringsSep "\n" cfg.exclude;
        MACHINE = config.networking.hostName;
      };
    in
    {
      options.mountainous.korriSaves = {
        sources = mkOption {
          type = types.attrsOf (types.strMatching "/[^ ]+");
          description = "Name in the snapshot, and the subvolume.";
          default = {
            korri = "/var/lib/korri";
            korrid = "/var/lib/korrid";
            home = "/home/korri";
          };
        };
        keep = mkOption {
          type = types.ints.positive;
          default = 48;
          description = "Snapshots that stay. A game that is deleted gives its room back when the last of them is gone.";
        };
        exclude = mkOption {
          type = types.listOf types.str;
          description = "restic patterns that stay out of the copy.";
          default = [
            "steamapps/common"
            "steamapps/downloading"
            "steamapps/shadercache"
            "steamapps/temp"
            "/home/.cache"
          ];
        };
        copy = {
          enable = lib.mkEnableOption "the copy on another machine";
          store = mkOption {
            type = types.str;
            default = "unzen";
            description = "Host that keeps the copy; it needs the korri-saves-store layer.";
          };
          passwordFile = mkOption {
            type = types.str;
            default = config.sops.secrets.korri-saves-password.path;
            defaultText = "the host's korri-saves-password";
          };
          storeKey = mkOption {
            type = types.str;
            default = fleet.hostKeys.${cfg.copy.store};
            defaultText = "the store's host key";
          };
        };
      };

      config = lib.mkMerge [
        {
          assertions = lib.mapAttrsToList (name: path: {
            assertion = (config.fileSystems.${path}.fsType or null) == "bcachefs";
            message = "korriSaves.${name}: ${path} has to be a bcachefs subvolume, mounted by itself.";
          }) cfg.sources;
          systemd.tmpfiles.rules = [ "d ${snapshots} 0700 root root -" ];
          systemd.services.korri-snapshots = {
            description = "Snapshot Korri's saves and settings";
            unitConfig.RequiresMountsFor = lib.attrValues cfg.sources;
            inherit environment;
            script = "${lib.getExe run} snapshot";
            serviceConfig = {
              Type = "oneshot";
              Nice = 10;
            };
          };
          systemd.timers.korri-snapshots = {
            wantedBy = [ "timers.target" ];
            timerConfig.OnCalendar = "hourly";
          };
        }
        (lib.mkIf cfg.copy.enable {
          programs.ssh.knownHosts.${hostKeyAlias}.publicKey = cfg.copy.storeKey;
          environment.systemPackages = [ restic ];
          systemd.services.korri-saves = {
            description = "Copy Korri's saves and settings, encrypted, to ${cfg.copy.store}";
            wants = [ "network-online.target" ];
            requires = [ "korri-snapshots.service" ];
            after = [
              "network-online.target"
              "tailscaled.service"
              "korri-snapshots.service"
            ];
            inherit environment;
            script = "${lib.getExe run} copy";
            serviceConfig = {
              Type = "oneshot";
              Nice = 19;
              IOSchedulingClass = "idle";
              MemoryHigh = "2G";
              TimeoutStartSec = "4h";
            };
          };
          systemd.timers.korri-saves = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = "00/6:30";
              Persistent = true;
            };
          };
        })
      ];
    };
in
{
  nixos.modules.korri-saves = {
    imports = [ layer ];
  };
  # Apart from the layer, so that the VM test needs no secrets.
  nixos.modules.korri-saves-secrets =
    { config, lib, ... }:
    {
      sops.secrets.korri-saves-password = lib.mkIf config.mountainous.korriSaves.copy.enable {
        sopsFile = ../../../secrets/hosts + "/${config.networking.hostName}.yaml";
        mode = "0400";
      };
    };

  # The machine that keeps the copy. It sees only encrypted data. Nothing is here while no sender's copy is on.
  nixos.modules.korri-saves-store =
    {
      config,
      lib,
      pkgs,
      ...
    }@args:
    let
      inherit (config.mountainous.korriSavesStore) client;
    in
    {
      options.mountainous.korriSavesStore.client = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = sender lib config.networking.hostName;
        defaultText = "the host whose copy is on and names this one";
        description = "The host that may store its copy here. null: none.";
      };
      config = lib.mkIf (client != null) (
        (backups lib).store {
          inherit account client;
          appendOnly = true;
          title = "Korri saves";
          clientKey = fleet.hostKeys.${client};
          unit = "korri-saves";
          # Two runs.
          hours = 13;
          onCalendar = "15:40";
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        } args
      );
    };

  perSystem =
    { pkgs, lib, ... }:
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        # Both ends as they would be with the switch on, on the real hosts.
        korri-saves =
          let
            zao = self.nixosConfigurations.zao;
            on = zao.extendModules {
              modules = [ { mountainous.korriSaves.copy.enable = lib.mkForce true; } ];
            };
            name = on.config.mountainous.korriSaves.copy.store;
            store = self.nixosConfigurations.${name};
            storeOn = store.extendModules {
              modules = [ { mountainous.korriSavesStore.client = lib.mkForce "zao"; } ];
            };
            problems =
              lib.optional (name == "zao") "the copy stays on the machine it protects"
              ++ lib.optional (!(on.config.systemd.timers ? korri-saves)) "nothing starts the copy"
              ++ lib.optional (
                zao.config.mountainous.korriSaves.copy.enable
                != (store.config.mountainous.korriSavesStore.client == "zao")
              ) "one end is on and the other is off"
              ++ (backups lib).problems {
                inherit account;
                host = "zao";
                appendOnly = true;
                senderKey = fleet.hostKeys.zao;
                store = storeOn.config;
              };
          in
          if problems == [ ] then
            pkgs.runCommand "korri-saves" { } "touch $out"
          else
            throw "korri-saves:\n  ${lib.concatStringsSep "\n  " problems}";
        korri-saves-vm = import ./_tests/korri-saves-vm.nix {
          inherit pkgs layer account;
          backups = backups lib;
          poolCopies = config.nixos.modules.pool-copies;
        };
      };
    };
}
