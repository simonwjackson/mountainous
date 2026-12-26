# Launched work: the builds and tests that forgerie-launch starts, and Nix's
# own builds. This module only puts the files of ./files in place; what they
# set, and why, stands in them, and a plain Ubuntu machine uses the same files
# (docs/decisions/launched-work.md).
#
# The launcher itself is not here. Its own install script puts its program,
# service and settings (this machine's roles among them) in simon's home:
# packaging/launch in simonwjackson/forgerie-rs.
{ lib, ... }:
let
  dropin = file: {
    text = builtins.readFile file;
    overrideStrategy = "asDropin";
  };

  launch =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      launchCap = pkgs.writeShellApplication {
        name = "launch-cap";
        runtimeInputs = [ pkgs.coreutils ];
        text = builtins.readFile ./files/launch-cap;
        # It runs on when one look fails.
        bashOptions = [ ];
      };
    in
    {
      options.mountainous.launch.builds = lib.mkEnableOption "builds on this machine: a cap for nix-daemon, and caps that follow the free memory";

      config = lib.mkMerge [
        { systemd.user.units."launch.slice" = dropin ./files/launch.slice.conf; }
        (lib.mkIf config.mountainous.launch.builds {
          systemd.units."builds.slice" = dropin ./files/builds.slice.conf;
          # mkForce: memoryHigh and memoryMax of fleet.builders.<name> have no
          # effect on a machine that builds; builds.slice has the cap. This one
          # counts until the daemon has moved there: a build that runs through
          # the switch holds it in system.slice until its next restart.
          mountainous.memoryGuard.nixDaemon = {
            memoryHigh = lib.mkForce "infinity";
            memoryMax = lib.mkForce "85%";
          };
          systemd.services.nix-daemon.serviceConfig = {
            Slice = "builds.slice";
            OOMScoreAdjust = 1000;
          };
          systemd.services.launch-cap = {
            description = "Memory cap of launched work: what the rest of the machine leaves";
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              ExecStart = lib.getExe launchCap;
              # Also after a kill: the caps must not stay at an old measurement.
              ExecStopPost = "${lib.getExe launchCap} --fixed";
              Restart = "always";
              RestartSec = 5;
              MemoryMax = "64M";
            };
          };
        })
      ];
    };

  behindServices = {
    systemd.slices.user.sliceConfig.CPUWeight = 10;
    # The last CPUWeight in the file counts.
    systemd.units."builds.slice".text = lib.mkForce (
      builtins.readFile ./files/builds.slice.conf + "CPUWeight=1\n"
    );
  };
in
{
  nixos.modules.launch = launch;
  # For tests that bring the launcher itself.
  flake.lib.launchModule = launch;

  # Nobody works at a server. Its services and games (system.slice,
  # korri.slice, both 100) come before what runs for a user, launched work
  # included, and nix-daemon's builds get a tenth of that again. Not where
  # people or chats live in user.slice.
  nixos.modules.launch-behind-services = behindServices;
  flake.lib.launchBehindServicesModule = behindServices;

  # The desktop runs in simon's session scope, beside his systemd, which has
  # launch.slice.
  nixos.modules.launch-behind-desktop.systemd.units."session-.scope" = {
    text = ''
      [Scope]
      CPUWeight=1000
    '';
    overrideStrategy = "asDropin";
  };

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.launch-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/launch-vm.nix { inherit pkgs launch behindServices; }
      );
    };
}
