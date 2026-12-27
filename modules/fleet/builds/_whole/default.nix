# A Nix build counts whole or not at all (whole.py). For a Nix daemon:
#   (import ./_whole { inherit pkgs; }).before / .after / .sweep <its group>
{ pkgs }:
let
  run =
    name: words:
    pkgs.writeShellScript "whole-build-${name}" ''
      PATH=${
        pkgs.lib.makeBinPath [ pkgs.systemd ]
      } exec ${pkgs.python3}/bin/python3 -I ${./whole.py} ${words}
    '';
in
{
  before = run "before" ''before "$1"'';
  after = run "after" "after";
  sweep = group: "${pkgs.coreutils}/bin/env WHOLE_GROUP=${group} ${run "sweep" "sweep"}";
}
