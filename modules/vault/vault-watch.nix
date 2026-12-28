# Looks at the password vault from outside the home, and tells Simon's phone
# when it is down, open to strangers, or older than Vaultwarden's newest
# release. vault-watch.py says how.
#
# It runs on the machine that keeps the backups, so it also notices a home
# without power. But then the message waits: ntfy, which carries every alert
# of the fleet, runs at home too (Rakku).
#
# To see what it found: journalctl -u vault-watch.
{ config, self, ... }:
let
  hosts = config.nixos.hosts;
  name = "vault-watch";
  stateDir = "/var/lib/${name}";
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            vault = system.config;
            store = vault.mountainous.features.vault-backup.store;
            watcher = self.nixosConfigurations.${store}.config;
            persisted = lib.concatMap (root: map (d: d.directory) root.directories) (
              lib.attrValues (watcher.environment.persistence or { })
            );
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          want (watcher.systemd.timers ? ${name}) "nobody watches the vault"
          ++ want (lib.hasInfix "--url ${vault.services.vaultwarden.config.DOMAIN} " (
            watcher.systemd.services.${name}.serviceConfig.ExecStart or ""
          )) "the watch looks at another address"
          ++ want (
            lib.elem stateDir persisted || watcher.fileSystems."/".fsType != "tmpfs"
          ) "a restart of ${store} forgets what was told"
        ) (lib.filterAttrs (h: _: lib.elem "vault" (hosts.${h}.layers or [ ])) self.nixosConfigurations)
      );
    in
    {
      checks.${name} =
        if problems != [ ] then
          throw "${name}:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand name { nativeBuildInputs = [ pkgs.python3 ]; } ''
            python3 ${./_tests/test_vault_watch.py} ${./vault-watch.py}
            touch $out
          '';
    };

  nixos.modules.vault-store =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      host = config.mountainous.features.vault-store.client;
      url = self.nixosConfigurations.${host}.config.services.vaultwarden.config.DOMAIN;
      secrets = config.sops.secrets;
      notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
    in
    {
      config = lib.mkMerge [
        {
          users.groups.${name} = { };
          users.users.${name} = {
            isSystemUser = true;
            group = name;
          };
          systemd.services.${name} = {
            description = "Tell Simon when the password vault is down, open or old";
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "tailscaled.service"
            ];
            environment = {
              NOTIFY_URL = config.mountainous.notifications.server;
              NOTIFY_TOKEN_FILE = "%d/token";
              NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
            };
            serviceConfig = {
              Type = "oneshot";
              ExecStart = lib.concatStringsSep " " [
                "${pkgs.python3}/bin/python3 ${./vault-watch.py}"
                "--url ${url}"
                "--host ${host}"
                "--releases https://api.github.com/repos/dani-garcia/vaultwarden/releases/latest"
                "--state ${stateDir}/state.json"
                "--notify ${notify}/bin/notify"
              ];
              User = name;
              Group = name;
              StateDirectory = name;
              StateDirectoryMode = "0700";
              LoadCredential = [
                "token:${secrets.notify-agent-token.path}"
                "button:${secrets.notify-button-token.path}"
              ];
              TimeoutStartSec = "5min";
              CapabilityBoundingSet = "";
              NoNewPrivileges = true;
              PrivateDevices = true;
              PrivateTmp = true;
              ProtectHome = true;
              ProtectSystem = "strict";
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
                "AF_UNIX"
              ];
              RestrictSUIDSGID = true;
              SystemCallArchitectures = "native";
              UMask = "0077";
            };
          };
          systemd.timers.${name} = {
            wantedBy = [ "timers.target" ];
            timerConfig.OnCalendar = "*:0/5";
          };
        }

        # A tmpfs root would forget what was told.
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
            [
              {
                directory = stateDir;
                user = name;
                group = name;
                mode = "0700";
              }
            ];
        })
      ];
    };
}
