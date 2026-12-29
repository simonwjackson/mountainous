# Storage alerts for a host whose root is a bcachefs pool that starts without a missing disk. That start is quiet, so the
# probe compares the pool with the labels it should have (/etc/storage-health/root-members).
{ self, ... }:
{
  nixos.modules.storage-alerts-pool =
    {
      config,
      enrolled,
      lib,
      pkgs,
      ...
    }:
    {
      options.mountainous.features.storage-alerts.rootMembers = lib.mkOption {
        type = lib.types.nonEmptyListOf (lib.types.strMatching "[a-z0-9.]+");
        description = "Labels of the disks of the root pool.";
      };
      config = {
        environment.etc."storage-health/root-members".text =
          lib.concatLines config.mountainous.features.storage-alerts.rootMembers;
        # Its tokens are secrets.
        mountainous.features.storage-alerts = lib.mkIf enrolled {
          enable = true;
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
          tokenFile = config.sops.secrets.storage-alerts-token.path;
          buttonTokenFile = config.sops.secrets.notify-button-token.path;
          units = [ "bcachefs-scrub-root.service" ];
        };
        sops.secrets = lib.mkIf enrolled {
          storage-alerts-token = {
            sopsFile = ../../../secrets/notify/storage-unzen.yaml;
            mode = "0400";
          };
        };
      };
    };
}
