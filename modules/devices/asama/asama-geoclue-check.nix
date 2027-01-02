# GeoClue must live through a restart of dmail (_system/geoclue), and asama must run
# the patched one.
{ self, ... }:
{
  perSystem = { pkgs, lib, system, ... }: lib.optionalAttrs (system == "x86_64-linux") {
    checks.asama-geoclue =
      let
        asama = self.nixosConfigurations.asama;
        patched = asama.pkgs.callPackage ./_system/geoclue/package.nix { };
      in
      assert asama.config.systemd.services.geoclue.serviceConfig.ExecStart == [ "" "${patched}/libexec/geoclue" ];
      import ./_system/geoclue/test.nix { inherit pkgs; };
  };
}
