# Vector5 (_session/denial/vector5.nix), as the devices install it, on an
# aarch64 builder.
{ self, ... }:
{
  perSystem =
    { lib, ... }:
    let
      asama = self.nixosConfigurations.asama;
      installed = lib.findFirst (p: (p.pname or "") == "vector5") null asama.config.environment.systemPackages;
    in
    {
      checks.vector5 =
        assert lib.assertMsg (installed != null) "vector5: asama does not install it";
        asama.pkgs.callPackage ./_session/denial/vector5-test.nix {
          vector5 = installed;
          browser = asama.config.mountainous.ungoogledChromium.package;
        };
    };
}
