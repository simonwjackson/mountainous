{ self, ... }:
{
  nixos.modules.storage-alerts-media =
    { config, pkgs, ... }:
    let
      towadaHere = config.mountainous.features.towada.enable;
    in
    {
      mountainous.features.storage-alerts = {
        enable = true;
        notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
        tokenFile = config.sops.secrets.storage-alerts-token.path;
        buttonTokenFile = config.sops.secrets.notify-button-token.path;
        units = [
          "media-storage-ready.service"
          "media-storage-health.service"
          "media-storage-failed.service"
          "media-library-mover@.service"
          "bcachefs-scrub-root.service"
        ]
        ++ (
          if towadaHere then
            [
              "towada-admission.service"
              "srv-lakes-towada.mount"
              "bcachefs-scrub-srv-lakes-towada.service"
              "jellyfin.service"
            ]
          else
            [ "net-mountainous-zao-media.mount" ]
        )
        ++ [
          "srv-media\\x2dlibrary\\x2dview-movies.mount"
          "srv-media\\x2dlibrary\\x2dview-tv.mount"
          "srv-range-media-movies.mount"
          "srv-range-media-tv.mount"
        ];
      };
    };
}
