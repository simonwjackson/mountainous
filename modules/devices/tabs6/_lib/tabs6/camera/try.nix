# The first two visits to the ultra-wide camera. Nothing of it starts by itself.
{ pkgs }:
let
  inherit (import ../../../../_dsp-sensors/cross.nix { inherit pkgs; }) buildPkgs;
  v4l = pkgs.v4l-utils.override { withGUI = false; }; # its windows bring all of Qt
in
buildPkgs.writeTextFile {
  name = "tabs6-camera-try";
  executable = true;
  checkPhase = "${buildPkgs.runtimeShell} -n $target";
  text = ''
    #!${pkgs.runtimeShell}
    export PATH=${pkgs.lib.makeBinPath (with pkgs; [ coreutils gnugrep gnused gawk diffutils kmod systemd python3 ] ++ [ v4l ])}
    picture=${./picture.py}
    ${builtins.readFile ./try.sh}
  '';
}
