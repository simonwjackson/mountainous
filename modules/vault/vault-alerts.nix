{ config, self, ... }:
let
  hosts = config.nixos.hosts;
in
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
    { pkgs, lib, ... }:
    let
      # What the hosts of the vault call themselves. A name that the filter does
      # not know is an alert that Asama never shows.
      senders =
        layer: prefix:
        map (h: "${prefix}-${h}") (
          lib.attrNames (lib.filterAttrs (_: host: lib.elem layer host.layers) hosts)
        );
      unknown = lib.filter (
        name:
        !(lib.hasInfix "\t\"${name}\",\n" (
          builtins.readFile ../monitoring/notifications/_packages/notify-sync/vault.go
        ))
      ) (senders "vault" "vault-backup" ++ senders "vault-store" "vault-backup" ++ senders "vault-pull" "vault-pull");
      units = self.nixosConfigurations.asama.config.systemd.user.services;
    in
    {
      checks.vault-alerts =
        assert lib.assertMsg (unknown == [ ]) "vault.go does not know ${toString unknown}";
        assert !(units ? notifyd);
        assert builtins.elem "denial-session.target" units.vault-alerts.wantedBy;
        pkgs.runCommand "vault-alerts" { } ''
          test -x ${self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync}/bin/vault-alerts
          touch $out
        '';
    };
}
