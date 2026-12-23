# Flatpak with Flathub, and a declared list of apps: the `flatpak` layer.
# Asama takes it (modules/hosts/asama.nix).
#
# NixOS ships Flatpak but no declarative app list. `mountainous.flatpak.apps`
# fills that gap with one system unit: it adds Flathub if it is missing and
# installs any listed app that is not installed yet. It never removes or
# updates apps, so a hand-installed app or a user's update is left alone;
# `flatpak update` stays a manual or app-store action.
#
# Flatpak apps bring their own runtime, so they do not see host-only drivers
# such as asama's Iris VA-API driver (lib/nx809j/system/video.nix): video in
# a Flatpak player decodes in software unless the runtime has a driver for
# the hardware.
{
  nixos.modules.flatpak =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.flatpak;
    in
    {
      options.mountainous.flatpak.apps = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "cafe.avery.Delfin" ];
        description = "Flathub app IDs to install system-wide if missing.";
      };

      config = {
        services.flatpak.enable = true;
        # Flatpak apps open files and links through the desktop portal.
        xdg.portal.enable = lib.mkDefault true;

        systemd.services.flatpak-apps = {
          description = "Flathub remote and declared Flatpak apps";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          path = [ config.services.flatpak.package ];
          serviceConfig = {
            Type = "oneshot";
            # Downloads can take a while on mobile data; retry on failure.
            Restart = "on-failure";
            RestartSec = 60;
          };
          script = ''
            flatpak remote-add --system --if-not-exists flathub \
              https://dl.flathub.org/repo/flathub.flatpakrepo
            for app in ${lib.escapeShellArgs cfg.apps}; do
              flatpak info --system "$app" >/dev/null 2>&1 && continue
              flatpak install --system --noninteractive --assumeyes flathub "$app"
            done
          '';
        };
      };
    };
}
