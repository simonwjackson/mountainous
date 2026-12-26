# Launched work on zao: Nix's builds and what forgerie-launch starts, under one
# rule. The chats and Forgerie come first here. The files are copies of
# modules/fleet/launch/files on main-candidate, which has the reasons and the
# VM test; change them there first.
#
# Nothing here is about agents' commands, chats or simonwjackson's systemd:
# Simon wants those left alone (2026-12-25).
{
  lib,
  pkgs,
  ...
}: let
  dropin = file: {
    text = builtins.readFile file;
    overrideStrategy = "asDropin";
  };
  launchCap = pkgs.writeShellApplication {
    name = "launch-cap";
    runtimeInputs = [pkgs.coreutils];
    text = builtins.readFile ./launch/launch-cap;
    bashOptions = [];
  };
in {
  systemd.user.units."launch.slice" = dropin ./launch/launch.slice.conf;
  systemd.units."builds.slice" = dropin ./launch/builds.slice.conf;
  systemd.services.nix-daemon.serviceConfig = {
    Slice = "builds.slice";
    OOMScoreAdjust = 1000;
    # MemoryMax of 35 % (11 GB; default.nix) stays: the smaller of the two caps
    # counts. The slice gives a build what is free; the 35 % keeps one build
    # from taking the room of the chats, which cannot wait for the kernel to end
    # it. The daemon had 4.5 GB at its peak here (memory.peak, 2026-12-25), so
    # 11 GB stops only a build that runs away. It can go when the chats have
    # left zao.
    # MemoryHigh would make a build between 25 and 35 % crawl, since it has no
    # swap, until systemd-oomd ends the daemon with all builds.
    MemoryHigh = "infinity";
  };
  systemd.services.launch-cap = {
    description = "Memory cap of launched work: what the rest of the machine leaves";
    wantedBy = ["multi-user.target"];
    serviceConfig = {
      ExecStart = lib.getExe launchCap;
      # Also after a kill: the caps must not stay at an old measurement.
      ExecStopPost = "${lib.getExe launchCap} --fixed";
      Restart = "always";
      RestartSec = 5;
      MemoryMax = "64M";
    };
  };
}
