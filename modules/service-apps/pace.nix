{
  nixos.modules.pace = { inputs, pkgs, ... }: {
    mountainous.serviceApps.pace = (import ../../lib/pace-service.nix { inherit pkgs inputs; }) // {
      input = "pace";
      port = 4321;
      schedule = "*-*-* 04:55:00 UTC";
    };
  };
}
