# A Nix build counts whole or not at all. The two hooks for a Nix daemon:
#   (import ./_whole { inherit pkgs nix; }).before / .after
{ pkgs, nix }:
let
  script =
    name: file:
    pkgs.writeShellScript name (
      ''
        PATH=${
          pkgs.lib.makeBinPath [
            pkgs.coreutils
            pkgs.gawk
            pkgs.util-linux
            nix
          ]
        }
      ''
      + builtins.readFile ./count.sh
      + builtins.readFile file
    );
in
{
  before = script "whole-build-before" ./before.sh;
  after = script "whole-build-after" ./after.sh;
}
