# GPS by hand, without an installed module (docs/operations/rokko-gps.md). Nothing of
# it starts by itself. The log may hold a position: it stays in /run, for root.
{ pkgs, gnss }:
let
  inherit (import ../../../../_dsp-sensors/cross.nix { inherit pkgs; }) buildPkgs;
in
buildPkgs.writeTextFile {
  name = "tabs6-gnss-try";
  executable = true;
  checkPhase = "${buildPkgs.runtimeShell} -n $target";
  text = ''
    #!${pkgs.runtimeShell}
    export PATH=${pkgs.lib.makeBinPath (with pkgs; [ coreutils gnugrep diffutils systemd curl ])}
    gnss=${gnss}/bin/tabs6-gnss
    ${builtins.readFile ./try.sh}
  '';
}
