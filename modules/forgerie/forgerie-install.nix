# fuji puts new versions of Forgerie in by itself (layer forgerie-install, beside forgerie-falls).
{ config, inputs, ... }:
let
  flake = config;
in
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.forgerie-install-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/install-vm.nix {
          inherit lib pkgs;
          forgerie = flake.nixos.modules.forgerie;
          falls = import ./_lib/falls.nix;
        }
      );
      checks.forgerie-install =
        pkgs.runCommand "forgerie-install"
          {
            nativeBuildInputs = [
              pkgs.git
              pkgs.python3
            ];
          }
          ''
            cp ${./update.py} update.py; cp ${./_install/install.py} install.py; cp ${./_tests/install_cases.py} cases.py
            HOME=$PWD python3 -B cases.py && touch $out
          '';
    };

  nixos.modules.forgerie-install = {
    imports = [ ./_lib/install.nix ];
    mountainous.forgerieInstall.back = inputs.forgerie-tools.cross.aarch64-linux.back;
  };
}
