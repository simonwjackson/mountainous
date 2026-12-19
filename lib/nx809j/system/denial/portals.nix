# Portal routing for every Denial device: asama (../denial.nix) and the
# Galaxy Tab S6 (lib/tabs6/denial.nix). From upstream's denial-portals.conf.
# Each host sets xdg.portal.enable itself.
{
  pkgs,
  denial,
}:
{
  extraPortals = [
    denial
    pkgs.xdg-desktop-portal-gtk
    pkgs.xdg-desktop-portal-wlr
  ];
  config.Denial = {
    default = [ "gtk" ];
    "org.freedesktop.impl.portal.Settings" = [
      "denial"
      "gtk"
    ];
    "org.freedesktop.impl.portal.Access" = [
      "denial"
      "gtk"
    ];
    # 0.7.2: denial-portal holds the screen on for sandboxed apps that
    # ask through the Inhibit portal (#412).
    "org.freedesktop.impl.portal.Inhibit" = [ "denial" ];
    # No Lockdown backend: Denial has no lockdown policy. Through the gtk
    # default, GTK's backend read GNOME's org.gnome.system.location enabled,
    # which nobody sets and whose schema default is false, so the Location
    # portal refused every app with "Location services disabled"
    # (2026-12-19). With none, xdg-desktop-portal uses its built-in
    # lockdown, every key false (camera, save to disk and printing were
    # false through GTK too). Denial's GeoClue agent and nx809j-privacy
    # still decide which app gets location.
    "org.freedesktop.impl.portal.Lockdown" = [ "none" ];
    "org.freedesktop.impl.portal.ScreenCast" = [ "wlr" ];
    "org.freedesktop.impl.portal.Screenshot" = [ "wlr" ];
  };
}
