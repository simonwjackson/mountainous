# Launched work: the builds and tests that forgerie-launch starts, and Nix's
# own builds. This module only puts the files of ./files in place; what they
# set, and why, stands in them, and a plain Ubuntu machine uses the same files
# (docs/decisions/launched-work.md).
#
# The launcher itself is not here. Its own install script puts its program,
# service and settings (this machine's roles among them) in simon's home:
# packaging/launch in simonwjackson/forgerie-rs.

let
  dropin = file: {
    text = builtins.readFile file;
    overrideStrategy = "asDropin";
  };

  launch =
    {
      config,
      lib,
      ...
    }:
    {
      options.mountainous.launch.builds = lib.mkEnableOption "builds on this machine: Nix builds go first when memory runs out";

      config = lib.mkMerge [
        { systemd.user.units."launch.slice" = dropin ./files/launch.slice.conf; }
        (lib.mkIf config.mountainous.launch.builds {
          # When memory runs out, a Nix build goes before a main run (100).
          systemd.services.nix-daemon.serviceConfig.OOMScoreAdjust = 1000;
        })
      ];
    };

in
{
  nixos.modules.launch = launch;
  # For tests that bring the launcher itself.
  flake.lib.launchModule = launch;

  # The desktop runs in simon's session scope, beside his systemd, which has
  # launch.slice.
  nixos.modules.launch-behind-desktop.systemd.units."session-.scope" = {
    text = ''
      [Scope]
      CPUWeight=1000
    '';
    overrideStrategy = "asDropin";
  };

}
