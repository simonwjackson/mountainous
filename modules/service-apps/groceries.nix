{
  nixos.modules.groceries = { pkgs, ... }: {
    mountainous.serviceApps.groceries = (import ../../lib/groceries-service.nix { inherit pkgs; }) // {
      input = "groceries";
      port = 4382;
      schedule = "*-*-* 04:15:00 UTC";
    };
  };
}
