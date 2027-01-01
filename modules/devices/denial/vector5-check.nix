# Vector5 (_session/denial/vector5.nix), as the devices install it, on an
# aarch64 builder.
{ self, inputs, ... }:
{
  perSystem =
    { lib, system, ... }:
    let
      asama = self.nixosConfigurations.asama;
      installed = lib.findFirst (p: (p.pname or "") == "vector5") null asama.config.environment.systemPackages;
    in
    {
      checks = {
        vector5 =
          assert lib.assertMsg (installed != null) "vector5: asama does not install it";
          asama.pkgs.callPackage ./_session/denial/vector5-test.nix {
            vector5 = installed;
            browser = asama.config.mountainous.ungoogledChromium.package;
          };
      }
      # The package's Firefox with our window in it, on upstream's own check, as
      # x86_64: emulated, as a device's build is, Firefox hangs. Vector5's program
      # takes no part in it, so a stand-in saves its compile.
      // lib.optionalAttrs (system == "x86_64-linux") {
        vector5-firefox =
          let
            pkgs = import inputs.nixpkgs { inherit system; };
            standIn = pkgs.runCommand "vector5-stand-in" { version = installed.version; } ''
              install -Dm755 ${pkgs.hello}/bin/hello $out/bin/vector5
            '';
          in
          pkgs.callPackage ./_session/denial/vector5.nix {
            denialAppsSource = inputs.denial-apps-source;
            gpuiSource = null;
            phonewaveSource = null;
            cross.call = _: _: standIn;
          };
      };
    };
}
