# Unzen schedules the update. Only Yari owns the application profile.
{ inputs, ... }:
let
  hosts = [ "yari" ];
in
{
  mountainous.appProfiles.openclaw = {
    inherit hosts;
    package =
      system:
      import ./_lib/openclaw-package.nix {
        pkgs = inputs.nixpkgs.legacyPackages.${system};
        inherit inputs;
      };
    activation = _: ''
      set -euo pipefail
      control=$(readlink -e /run/current-system/sw/bin/openclaw-profile-control)
      /run/wrappers/bin/sudo -n "$control" restart-and-check
    '';
  };
  nixos.modules.base =
    { config, lib, ... }:
    {
      mountainous.appUpdates.openclaw = lib.mkIf (config.networking.hostName == "unzen") {
        input = "nix-openclaw";
        inherit hosts;
        schedule = "Sun *-*-* 02:15:00 America/Denver";
        gateFile = "/var/lib/app-updater/enabled-openclaw";
        sourceBranch = "main-candidate";
        # Finish or abort by 06:15, before the 07:00 morning brief.
        timeout = "4h";
        # A late catch-up could overlap the brief despite the job timeout.
        persistent = false;
        checks = [
          "openclaw"
          "openclaw-config"
        ];
      };
    };
}
