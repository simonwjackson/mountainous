{ self, ... }:
{
  nixos.modules.valhalla-routing = { config, pkgs, ... }: {
    mountainous.features.valhalla = {
      # Denver to Colorado Springs: a new US extract must route it.
      smokeRequest = {
        locations = [
          {
            lat = 39.7392;
            lon = -104.9903;
          }
          {
            lat = 38.8339;
            lon = -104.8214;
          }
        ];
        costing = "auto";
      };
      # A build that failed all its tries reaches the phone like a storage
      # alert, with the same publish-only token.
      alert = {
        notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        tokenFile = config.sops.secrets.storage-alerts-token.path;
        buttonTokenFile = config.sops.secrets.notify-button-token.path;
      };
    };
  };
}
