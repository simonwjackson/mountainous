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
    "org.freedesktop.impl.portal.ScreenCast" = [ "wlr" ];
    "org.freedesktop.impl.portal.Screenshot" = [ "wlr" ];
  };
}
