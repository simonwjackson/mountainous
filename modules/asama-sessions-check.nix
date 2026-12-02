# Asama runs two desktops on one tty1: Denial (default) and Myoko's
# Hyprland desktop (lib/nx809j/system/hyprland-session.nix). Denial's
# session target binds graphical-session.target, so a user unit wanted by
# that target starts in Denial too. Only the phone's own units may; the
# desktop layer's units follow hyprland-session.target.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      # Units meant for both sessions (lib/nx809j/system).
      bothSessions = [
        "nx809j-privacy"
        "nx809j-slider"
      ];
      units = lib.filterAttrs (_: u: u.enable) c.systemd.user.services;
      wantedBy = target: lib.attrNames (lib.filterAttrs (_: u: builtins.elem target u.wantedBy) units);
      inDenial = lib.subtractLists bothSessions (wantedBy "graphical-session.target");
      login = c.environment.loginShellInit;
    in
    {
      checks.asama-sessions =
        assert lib.assertMsg (inDenial == [ ])
          "asama: these user units would also start in Denial; add them to hyprlandOnly in lib/nx809j/system/hyprland-session.nix: ${toString inDenial}";
        assert lib.assertMsg (builtins.elem "quickshell" (wantedBy "hyprland-session.target"))
          "asama: Quickshell does not start with Hyprland";
        assert lib.assertMsg (!c.services.greetd.enable) "asama: greetd would take tty1 from Denial's autologin";
        assert lib.assertMsg (c.services.getty.autologinUser == "simon") "asama: tty1 no longer logs simon in";
        # The Hyprland request is read before Denial's block execs Denial.
        assert lib.assertMsg (
          lib.hasInfix "mountainous-next-session" login
          && lib.hasInfix "start-mountainous" login
          && !(lib.hasInfix "denial-session" (builtins.head (lib.splitString "start-mountainous" login)))
        ) "asama: the Hyprland request is not read before Denial starts";
        pkgs.runCommand "asama-sessions" { } "touch $out";
    };
}
