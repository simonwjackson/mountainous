# A Korri host that builds (Aka, Zao).
#
# Korri's device-cache policy forces max-jobs to 0, meant for handheld devices. A fleet builder must build what it is
# sent. Priority 49 beats that module's mkForce (50). It uses the federation's job count, not "auto": auto with cores = 4
# allowed 48 build threads on Aka's 12 and stalled GPU test runs. Remove this layer when device-cache leaves max-jobs to
# builders. Its forwarding stays off (builders = "", distributedBuilds = false).
{ config, ... }:
let
  inherit (config) fleet;
in
{
  nixos.modules.korri-builder =
    { config, lib, ... }:
    {
      nix.settings.max-jobs = lib.mkOverride 49 fleet.builders.${config.networking.hostName}.maxJobs;
    };
}
