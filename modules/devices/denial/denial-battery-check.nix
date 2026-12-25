# Every Denial device runs UPower (modules/devices/denial/_session/denial/battery.nix):
# Settings > Battery reads the battery only through it. asama lost it on
# 2026-12-13 with the desktop layer, and the page said UPower does not run.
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
      ok =
        host:
        assert lib.assertMsg self.nixosConfigurations.${host}.config.services.upower.enable
          "${host}: UPower is off, so Denial's Settings > Battery cannot read the battery; import modules/devices/denial/_session/denial/battery.nix";
        true;
    in
    {
      checks.denial-battery =
        assert lib.all ok hosts;
        pkgs.runCommand "denial-battery" { } "touch $out";
    };
}
