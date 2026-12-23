# The `artcraft` layer: ArtCraft apps (getartcraft.com) as release AppImages.
# Asama takes it (modules/hosts/asama.nix).
#
# No ArtCraft app is on Flathub, and the .flatpak release bundles have no
# remote to update from. Each app publishes an AppImage per release, and
# ArtCraft Launcher updates AppImages it finds in ~/Applications. So Nix
# declares which apps are there, never their versions:
#
#   - `artcraft-apps`, a user oneshot, installs each declared app's latest
#     release AppImage into ~/Applications when the app is missing, checked
#     against the release's SHA256SUMS.txt, with a menu entry the launcher
#     owns (its X-ArtCraft-Launcher mark). It never replaces a file and never
#     installs an older version than one that is there. A timer repeats it
#     daily and after each boot; a failed run retries.
#   - Apps the launcher's catalog does not carry are `follow` apps: the unit
#     itself installs their newer releases and removes the older copy.
#     ArtCraft Studio is one (not in getartcraft.com/launcher-catalog.toml,
#     2026-12-18). So is the launcher: its experimental flake fails to
#     build (craft-launcher e93a51f, 2026-12-18: Cargo rejects its egui
#     patch offline), and its build.rs fetches that catalog, which the Nix
#     sandbox forbids. It runs as its AppImage too.
#   - `programs.appimage` with binfmt runs AppImages through appimage-run.
{ self, ... }:
let
  # The apps this layer knows: their release repository, and who updates them.
  catalog = {
    artcraft-launcher = {
      repo = "storytold/craft-launcher";
      mode = "follow";
    };
    photocraft = {
      repo = "storytold/photocraft";
      mode = "install";
    };
    figcraft = {
      repo = "storytold/figcraft";
      mode = "install";
    };
    cadcraft = {
      repo = "storytold/cadcraft";
      mode = "install";
    };
    craft-anything = {
      repo = "storytold/craft-anything";
      mode = "install";
    };
    # ArtCraft Studio, the AI image and video app (Tauri).
    artcraft = {
      repo = "storytold/artcraft";
      mode = "follow";
    };
  };

  # The install script; the check runs the same one on its own system.
  mkInstaller =
    pkgs:
    pkgs.writeShellApplication {
      name = "artcraft-apps";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
        pkgs.findutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.gnused
        pkgs.squashfsTools
      ];
      text = builtins.readFile ./artcraft-apps.sh;
    };
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      unit = c.systemd.user.services.artcraft-apps;
    in
    {
      checks.artcraft =
        assert lib.assertMsg (
          c.programs.appimage.enable && c.programs.appimage.binfmt
        ) "asama: AppImages no longer run through appimage-run's binfmt";
        assert lib.assertMsg (
          c.mountainous.artcraft.apps == [
            "artcraft-launcher"
            "photocraft"
            "figcraft"
            "cadcraft"
            "craft-anything"
            "artcraft"
          ]
        ) "asama: the declared ArtCraft apps changed";
        assert lib.assertMsg (
          unit.environment.ARTCRAFT_ARCH == "aarch64"
        ) "asama: the unit would fetch another architecture's AppImages";
        assert lib.assertMsg (lib.elem "timers.target" c.systemd.user.timers.artcraft-apps.wantedBy)
          "asama: nothing starts the artcraft-apps timer";
        pkgs.runCommand "artcraft"
          {
            nativeBuildInputs = [
              pkgs.python3
              pkgs.squashfsTools
              (mkInstaller pkgs)
            ];
          }
          ''
            python3 ${./_tests/artcraft-apps.py}
            touch "$out"
          '';
    };

  nixos.modules.artcraft =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.artcraft;
      installer = mkInstaller pkgs;
      appLines = lib.concatMapStrings (
        id: "${id} ${catalog.${id}.repo} ${catalog.${id}.mode}\n"
      ) cfg.apps;
    in
    {
      options.mountainous.artcraft = {
        apps = lib.mkOption {
          type = lib.types.listOf (lib.types.enum (lib.attrNames catalog));
          default = [ ];
          example = [ "photocraft" ];
          description = "ArtCraft apps to keep installed as AppImages in ~/Applications.";
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "simon";
          description = "The user whose ~/Applications holds the apps.";
        };
      };

      config = {
        programs.appimage = {
          enable = true;
          binfmt = true;
        };

        systemd.user.services.artcraft-apps = lib.mkIf (cfg.apps != [ ]) {
          description = "Install the declared ArtCraft apps that are missing";
          unitConfig.ConditionUser = cfg.user;
          environment = {
            ARTCRAFT_APPS = appLines;
            ARTCRAFT_ARCH = pkgs.stdenv.hostPlatform.uname.processor;
          };
          serviceConfig = {
            Type = "oneshot";
            # A user unit cannot order itself after the system's
            # network-online.target; it waits for it instead.
            ExecStartPre = pkgs.writeShellScript "artcraft-wait-online" ''
              until ${pkgs.systemd}/bin/systemctl is-active --quiet network-online.target; do
                sleep 5
              done
            '';
            ExecStart = lib.getExe installer;
            # Downloads can fail on mobile data; retry until one run succeeds.
            Restart = "on-failure";
            RestartSec = 300;
            TimeoutStartSec = "2h";
            Nice = 10;
          };
        };

        systemd.user.timers.artcraft-apps = lib.mkIf (cfg.apps != [ ]) {
          description = "Install missing ArtCraft apps after boot and daily";
          unitConfig.ConditionUser = cfg.user;
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnStartupSec = "2min";
            OnCalendar = "daily";
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        };
      };
    };
}
