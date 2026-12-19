# Every Denial device routes portals through one file
# (lib/nx809j/system/denial/portals.nix), and that routing keeps the
# Location portal open: GTK's Lockdown backend reads a GNOME switch that is
# off by default, so the portal refused every app (2026-12-19).
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      routing = host: self.nixosConfigurations.${host}.config.xdg.portal.config.Denial or null;
      hosts = [
        "asama"
        "tabs6"
      ];
      lockdown = "org.freedesktop.impl.portal.Lockdown";
    in
    {
      checks.denial-portals =
        assert lib.all (
          host:
          lib.assertMsg ((routing host).${lockdown} or null == "none")
            "${host}: Denial's portals route Lockdown to a backend; GTK's turns the Location portal off"
        ) hosts;
        assert lib.assertMsg (
          routing "tabs6" == routing "asama"
        ) "tabs6 and asama route Denial's portals differently; keep one routing in lib/nx809j/system/denial/portals.nix";
        pkgs.runCommand "denial-portals" { } "touch $out";
    };
}
