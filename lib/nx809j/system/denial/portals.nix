# Portal routing for every Denial device: asama (../denial.nix) and the
# Galaxy Tab S6 (lib/tabs6/denial.nix): upstream's denial-portals.conf plus
# Lockdown. Each host sets xdg.portal.enable itself.
#
# The key is lowercase: xdg-desktop-portal lowercases XDG_CURRENT_DESKTOP
# (Denial) and reads only denial-portals.conf. Until 2026-12-19 this was
# config.Denial, so NixOS wrote /etc/xdg/xdg-desktop-portal/Denial-portals.conf,
# which xdg-desktop-portal never read; the routing in effect was the copy
# in Denial's package (share/xdg-desktop-portal/denial-portals.conf). This
# file now takes precedence over that copy (XDG_CONFIG_DIRS before
# XDG_DATA_DIRS), so it repeats every line of it.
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
  config.denial = {
    default = [ "gtk" ];
    "org.freedesktop.impl.portal.Settings" = [
      "denial"
      "gtk"
    ];
    "org.freedesktop.impl.portal.Access" = [
      "denial"
      "gtk"
    ];
    "org.freedesktop.impl.portal.AppChooser" = [
      "denial"
      "gtk"
    ];
    # Denial's own file picker (denial's local/file-chooser, drawn by the
    # Polkit agent's --file-chooser from nutus's local/file-chooser). An
    # Arch denial-portal, whose denial.portal does not list FileChooser,
    # leaves it to GTK.
    "org.freedesktop.impl.portal.FileChooser" = [
      "denial"
      "gtk"
    ];
    "org.freedesktop.impl.portal.RemoteDesktop" = [ "denial" ];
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
