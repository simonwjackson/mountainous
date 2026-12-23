{
  nixos.modules.storia = { pkgs, ... }: {
    mountainous.serviceApps.storia = (import ../../lib/storia-service.nix { inherit pkgs; }) // {
      input = "storia";
      port = 4390;
      schedule = "*-*-* 04:45:00 UTC";
    };
  };
}
