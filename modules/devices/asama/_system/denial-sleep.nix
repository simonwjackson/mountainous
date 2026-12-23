# The phone's sleep policy is nixos-nx809j's (hardware.nx809j.sleep), with
# asama's own nx809j-sleep: the flake's NixOS version plus Korri's frozen
# games, whose sinks stay RUNNING while they play nothing.
{ pkgs, ... }:
{
  hardware.nx809j.sleep.package = pkgs.runCommand "nx809j-sleep-asama" { } ''
    install -Dm755 ${../../denial/_session/denial/sleep/nx809j-sleep} $out/bin/nx809j-sleep
  '';
}
