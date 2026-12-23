{ pkgs }:
pkgs.writeShellApplication {
  name = "logbook-export";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.sqlite
  ];
  text = builtins.readFile ../logbook-export.sh;
}
