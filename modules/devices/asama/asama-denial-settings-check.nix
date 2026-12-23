# Asama's Denial settings are declared (docs/asama.md, "Settings"): the
# defaults file reaches /etc/xdg/denial as a copy deniald's watch sees, and
# scripts/denial-settings-capture keeps its merge and its guards.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      etc = self.nixosConfigurations.asama.config.environment.etc."xdg/denial/settings.json" or null;
    in
    {
      checks.asama-denial-settings =
        assert lib.assertMsg (etc != null) "asama: no /etc/xdg/denial/settings.json; Denial's settings are not declared";
        assert lib.assertMsg (etc.mode != "symlink") "asama: the Denial settings defaults must be a copy, or deniald misses a deploy's change";
        pkgs.runCommand "asama-denial-settings" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          mkdir -p scripts modules/devices/denial/_session/denial
          cp ${../../../scripts/denial-settings-capture} scripts/denial-settings-capture
          cp ${../../../scripts/test-denial-settings-capture.py} scripts/test-denial-settings-capture.py
          cp ${../denial/_session/denial/settings-defaults.json} modules/devices/denial/_session/denial/settings-defaults.json
          python3 scripts/test-denial-settings-capture.py
          touch $out
        '';
    };
}
