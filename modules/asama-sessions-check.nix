# Asama runs one desktop: Denial, started by simon's tty1 autologin. Myoko's
# Hyprland desktop was removed on 2026-12-13; this keeps it from coming back
# by accident through a shared layer.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
    in
    {
      checks.asama-sessions =
        assert lib.assertMsg (!c.services.greetd.enable) "asama: greetd would take tty1 from Denial's autologin";
        assert lib.assertMsg (c.services.getty.autologinUser == "simon") "asama: tty1 no longer logs simon in";
        assert lib.assertMsg (!(c.programs.hyprland.enable or false)) "asama: Hyprland is back; Denial is the only session";
        pkgs.runCommand "asama-sessions" { } "touch $out";
    };
}
