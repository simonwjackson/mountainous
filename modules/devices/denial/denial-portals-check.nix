# Every Denial device routes portals through one file
# (modules/devices/denial/_session/denial/portals.nix), xdg-desktop-portal reads it, and
# the routing keeps the Location portal open: GTK's Lockdown backend reads a
# GNOME switch that is off by default, so the portal refused every app
# (2026-12-19). The file picker is Denial Files (the denial-files backend),
# GTK's after it (2026-12-20); Settings > Apps > File picker changes it per
# user. Screen sharing goes through Denial, whose wlroots backend must ask
# Denial's portal for the source (0.7.15): with the one and not the other,
# every share fails or picks a screen by itself.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      hosts = [
        "asama"
        "daisen"
        "rokko"
      ];
      c = host: self.nixosConfigurations.${host}.config;
      # xdg-desktop-portal lowercases XDG_CURRENT_DESKTOP before it looks
      # for <desktop>-portals.conf.
      routing = host: (c host).xdg.portal.config.denial or null;
      file = host: (c host).environment.etc."xdg/xdg-desktop-portal/denial-portals.conf" or null;
      lockdown = "org.freedesktop.impl.portal.Lockdown";
      fileChooser = "org.freedesktop.impl.portal.FileChooser";
      ok =
        host:
        assert lib.assertMsg (
          !((c host).xdg.portal.config ? Denial)
        ) "${host}: xdg.portal.config.Denial writes Denial-portals.conf, which xdg-desktop-portal never reads; use config.denial";
        assert lib.assertMsg (file host != null) "${host}: no /etc/xdg/xdg-desktop-portal/denial-portals.conf";
        assert lib.assertMsg (
          (routing host).${lockdown} or null == "none"
        ) "${host}: Denial's portals route Lockdown to a backend; GTK's turns the Location portal off";
        # NixOS writes a list as the backends joined by ";".
        assert lib.assertMsg (
          (routing host).${fileChooser} or null == "denial-files;gtk"
        ) "${host}: Denial's portals must route FileChooser to denial-files, then gtk";
        assert lib.assertMsg (
          (routing host)."org.freedesktop.impl.portal.ScreenCast" or null == "denial"
          && (c host).xdg.portal.wlr.enable
          && (c host).xdg.portal.wlr.settings.screencast == {
            chooser_type = "dmenu";
            chooser_cmd = "${(c host).mountainous.denialDevice.denial}/bin/denial-portal --choose-source";
          }
        ) "${host}: ScreenCast must go to denial, and the wlr backend must choose with denial-portal --choose-source";
        true;
    in
    {
      checks.denial-portals =
        assert lib.all ok hosts;
        assert lib.assertMsg (
          lib.all (host: routing host == routing "asama") hosts
        ) "a Denial device routes its portals differently; keep one routing in modules/devices/denial/_session/denial/portals.nix";
        pkgs.runCommand "denial-portals" { } "touch $out";
    };
}
