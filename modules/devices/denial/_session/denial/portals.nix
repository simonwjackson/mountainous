# Portal routing for every Denial device: asama (../../../asama/_system/denial.nix) and the
# Galaxy Tab S6 (modules/devices/tabs6/_lib/tabs6/denial.nix): upstream's denial-portals.conf plus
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
  ];
  # 0.7.15: denial-portal asks which screens and windows an app may record,
  # and has this backend make each stream. The backend then asks the program
  # below which source it is, and that asks denial-portal, as upstream's
  # nix/module.nix sets it. Without it the backend would look for slurp.
  wlr = {
    enable = true;
    settings.screencast = {
      chooser_type = "dmenu";
      chooser_cmd = "${denial}/bin/denial-portal --choose-source";
    };
  };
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
    # The file picker apps get by default: Denial Files, the second
    # FileChooser backend (denial-files.portal,
    # org.freedesktop.impl.portal.desktop.denial-files, `denial-portal
    # --denial-files`, from denial's local/file-chooser-provider), drawn by
    # the Polkit agent's --denial-files (nutus's local/file-chooser); GTK
    # when it is missing. Upstream's own picker stays installed as
    # `denial`. Settings > Apps > File picker writes the user's choice over
    # this line in ~/.config/xdg-desktop-portal/denial-portals.conf
    # (nutus's local/file-picker-choice); xdg-desktop-portal 1.21.1 and
    # later take each interface from the first file that routes it, so the
    # other lines here still apply.
    "org.freedesktop.impl.portal.FileChooser" = [
      "denial-files"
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
    "org.freedesktop.impl.portal.ScreenCast" = [ "denial" ];
    "org.freedesktop.impl.portal.Screenshot" = [ "wlr" ];
  };
}
