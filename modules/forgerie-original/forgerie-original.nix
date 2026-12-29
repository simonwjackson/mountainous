# The original Forgerie: its session daemon, its page on loopback, and its tailnet name `forgerie`. The new one runs on fuji
# (modules/forgerie), never here.
#
# Its data are not made by this configuration. They come from the copy of the old zao, at the same paths, because every chat
# and worktree has those paths in it:
#
#   ~/.local/share/forgerie   the chats, archived ones too, and the agents' profile with its keys
#   ~/.config/forgerie        settings and a search key
#   ~/code                    what the projects point at
#
# NOTHING STARTS before the marker `.restored` lies in the data: without it the daemon would begin an empty store, and a
# half restored one would lose its index. docs/operations/zao.md makes the marker as the last step of the restore. It is not in
# the copy, so no copy brings it along.
#
# Both are user units with the names they always had: the app restarts itself by those names. A unit in
# ~/.config/systemd/user would win over these, so that folder is not restored.
{ inputs, self, ... }:
let
  forgerieOriginal =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.forgerieOriginal;
      home = "/home/${cfg.user}";
      data = "${home}/.local/share/forgerie";
      port = 8504;
      # What the old units took from nixpkgs at every start, and what its agents had from the old system.
      tools = [
        cfg.package
        pkgs.nodejs_24
        pkgs.python3
        pkgs.git
        pkgs.curl
        pkgs.util-linux
        pkgs.coreutils
        pkgs.bash
        pkgs.openssh
        pkgs.procps
        pkgs.ripgrep
        pkgs.fd
        pkgs.jq
        pkgs.bun
        pkgs.gitleaks
        pkgs.biome
        config.nix.package
      ];
      unit = {
        unitConfig = {
          ConditionUser = cfg.user;
          ConditionPathExists = "${data}/.restored";
        };
        wantedBy = [ "default.target" ];
        environment = {
          PATH = lib.mkForce "${lib.makeBinPath tools}:/run/wrappers/bin:%h/.nix-profile/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin";
          PI_WEB_CONFIG = "%h/.config/forgerie/config.json";
          PI_WEB_DATA_DIR = "%h/.local/share/forgerie";
          # The machine may run in UTC; the chats' days are Denver's.
          TZ = "America/Denver";
        };
        serviceConfig = {
          WorkingDirectory = "${cfg.package}/lib/forgerie";
          RestartSec = 3;
          TimeoutStopSec = 20;
        };
      };
      # Links in the data that point into the old system's store.
      relink = pkgs.writeShellScript "forgerie-original-relink" ''
        ln -sfn ${pkgs.azure-cli} ${data}/azure-cli
        for tool in ${pkgs.biome}/bin/biome ${pkgs.gitleaks}/bin/gitleaks ${pkgs.bun}/bin/bun; do
          link=${data}/agent/bin/''${tool##*/}
          if [ -L "$link" ]; then ln -sfn "$tool" "$link"; fi
        done
        # The app fetches this one again when it is not there.
        runtime=${data}/workspace-services/runtime
        if [ -L "$runtime" ] && [ ! -e "$runtime" ]; then rm "$runtime"; fi
      '';
    in
    {
      options.mountainous.forgerieOriginal = {
        user = lib.mkOption {
          type = lib.types.str;
          description = "Account that owns the chats and runs the agents.";
        };
        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.callPackage ./_package.nix {
            src = inputs.forgerie-original;
            durableProcessesSrc = inputs.pi-durable-processes;
          };
          defaultText = "built from the input forgerie-original";
          description = "The app.";
        };
      };
      config = {
        users.users.${cfg.user}.linger = true;
        systemd.user.services.forgerie-sessiond = lib.mkMerge [
          unit
          {
            description = "The original Forgerie: session daemon";
            environment.NODE_OPTIONS = "--max-old-space-size=12288";
            serviceConfig = {
              ExecStartPre = relink;
              ExecStart = "${lib.getExe pkgs.nodejs_24} dist/server/sessiond.js";
              EnvironmentFile = "-%h/.config/forgerie/sessiond.env";
              Restart = "always";
              # A shortage of memory that ends one command of an agent must not stop the daemon.
              OOMPolicy = "continue";
            };
          }
        ];
        systemd.user.services.forgerie-web = lib.mkMerge [
          unit
          {
            description = "The original Forgerie: page and API";
            wants = [ "forgerie-sessiond.service" ];
            after = [ "forgerie-sessiond.service" ];
            environment = {
              PI_WEB_SKIP_VERSION_CHECK = "true";
              FORGERIE_SPEECH_ALLOWED_HOSTS = "forgerie.hummingbird-lake.ts.net,127.0.0.1:${toString port},localhost:${toString port}";
            };
            serviceConfig = {
              ExecStart = "${lib.getExe pkgs.nodejs_24} dist/server/index.js";
              Restart = "on-failure";
            };
          }
        ];
      };
    };
in
{
  nixos.modules.forgerie-original =
    { enrolled, lib, ... }:
    {
      imports = [ forgerieOriginal ];
      # The name joins with the fleet's credentials, which only an enrolled host has.
      mountainous.tailnetNames.forgerie = lib.mkIf enrolled {
        description = "The original Forgerie's tailnet name";
        backend = "http://127.0.0.1:8504";
      };
    };

  perSystem =
    { pkgs, lib, ... }:
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        forgerie-original-vm = import ./_tests/forgerie-original-vm.nix {
          inherit pkgs forgerieOriginal;
          package = self.nixosConfigurations.zao.config.mountainous.forgerieOriginal.package;
        };
      };
    };
}
