# Every Denial device routes portals through one file
# (modules/devices/denial/_session/denial/portals.nix), xdg-desktop-portal reads it, and
# the routing keeps the Location portal open: GTK's Lockdown backend reads a
# GNOME switch that is off by default, so the portal refused every app
# (2026-12-19). The file picker is Denial Files (the denial-files backend),
# GTK's after it (2026-12-20); Settings > Apps > File picker changes it per
# user.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      hosts = [
        "asama"
        "daisen"
        "tabs6"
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
