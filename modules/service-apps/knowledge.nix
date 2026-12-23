{
  nixos.modules.knowledge = { inputs, pkgs, ... }: {
    mountainous.serviceApps.knowledge =
      (import ../../lib/knowledge-service.nix { inherit pkgs inputs; })
      // {
        input = "knowledge";
        port = 4381;
        schedule = "*-*-* 04:35:00 UTC";
      };
  };
}
