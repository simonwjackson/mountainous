{ self, ... }:
{
  nixos.modules.vault-alerts =
    { config, pkgs, ... }:
    {
      sops.secrets.notify-desktop-token = {
        sopsFile = ../../secrets/notify/asama.yaml;
        owner = "simon";
        mode = "0400";
      };
      systemd.user.services.vault-alerts = {
        description = "Show password vault alerts in Denial";
        wantedBy = [ "denial-session.target" ];
        partOf = [ "denial-session.target" ];
        unitConfig.ConditionUser = "simon";
        environment = {
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = config.sops.secrets.notify-desktop-token.path;
        };
        serviceConfig = {
          ExecStart = "${self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync}/bin/vault-alerts";
          Restart = "on-failure";
          RestartSec = 60;
          UMask = "0077";
          NoNewPrivileges = true;
        };
      };
    };

  perSystem =
    { pkgs, ... }:
    let
      units = self.nixosConfigurations.asama.config.systemd.user.services;
    in
    {
      checks.vault-alerts =
        assert !(units ? notifyd);
        assert builtins.elem "denial-session.target" units.vault-alerts.wantedBy;
        pkgs.runCommand "vault-alerts" { } ''
          test -x ${self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync}/bin/vault-alerts
          touch $out
        '';
    };
}
