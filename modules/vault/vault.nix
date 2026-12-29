# The household's password vault: Vaultwarden, the server for Bitwarden's apps,
# at https://vault.<tailnet>.
#
# Who can reach it: only the tailnet. Vaultwarden listens on loopback, and the
# one way in is its own tailnet name (modules/fleet/network/tailnet-names.nix):
# no LAN listener, no open port, no Funnel. Another person's tailnet reaches it
# once Simon shares the machine `vault` with that person in Tailscale.
#
# Who has an account: only whom `vault-invite <email>` on this host has invited,
# or the owner of an organization in the vault. Sign-up is closed, and so is
# the admin page: Vaultwarden has no admin token. `vault-invite` makes one for
# the few seconds it needs, in /run, and takes it away again. So no setting is
# ever saved from the admin page, and this file is the whole configuration.
#
# There is no mail server. docs/operations/vault.md says what does not work
# without one.
#
# Updates: the package has its own nixpkgs input, nixpkgs-vaultwarden. The
# watch (vault-watch.nix) tells Simon's phone when a newer release is out;
# docs/operations/vault.md has the commands.
#
# Backups and the restore: vault-backup.nix.
#
# The host is the one with the `vault` layer; the backups, the watch and the
# alerts follow it. On a host without the vault's files neither the server nor
# the tailnet name starts: an empty server would look like a lost vault, and an
# empty identity would join the tailnet as a second `vault`. Put the files there
# first (the runbook, "Move the vault to another host"). The host it left gets
# the layer `vault-away` (vault-away.nix).
{
  config,
  inputs,
  self,
  ...
}:
let
  hosts = config.nixos.hosts;
  # Bitwarden's apps from 2026.12.0 on need this version, and it closes two
  # security holes.
  minimum = "1.38.0";
  name = "vault";
  address = "127.0.0.1";
  port = 8222;
  invite = "/run/vault-invite";
  database = "/var/lib/vaultwarden/db.sqlite3";
  identityFile = "/var/lib/tsnet-proxy-${name}/tailnet/tailscaled.state";
  newest = system: (import inputs.nixpkgs-vaultwarden { inherit system; }).vaultwarden;
in
{
  perSystem =
    {
      pkgs,
      lib,
      system,
      ...
    }:
    let
      servers = lib.filterAttrs (_: s: s.config.services.vaultwarden.enable) self.nixosConfigurations;
      problemsOf =
        host: s:
        let
          c = s.config;
          v = c.services.vaultwarden;
          env = v.config;
          unit = c.systemd.services.vaultwarden;
          firewall = c.networking.firewall;
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        want (lib.versionAtLeast v.package.version minimum) "Vaultwarden is older than ${minimum}"
        ++ want (
          v.webVaultPackage.outPath == v.package.webvault.outPath
        ) "the web vault is not the one of this Vaultwarden"
        # Tailnet only.
        ++ want (env.ROCKET_ADDRESS == address) "Vaultwarden listens beyond loopback"
        ++ want (
          !(lib.elem env.ROCKET_PORT (
            firewall.allowedTCPPorts
            ++ lib.concatMap (i: i.allowedTCPPorts) (lib.attrValues firewall.interfaces)
          ))
        ) "the firewall opens Vaultwarden's port"
        ++ want (
          c.mountainous.tailnetNames.${name}.backend == "http://${address}:${toString env.ROCKET_PORT}"
        ) "the tailnet name does not lead to Vaultwarden"
        ++ want (!v.configureNginx) "nginx serves Vaultwarden too"
        ++ want (
          c.systemd.services."tsnet-proxy-${name}".unitConfig.ConditionPathExists == identityFile
          && unit.unitConfig.ConditionPathExists == database
        ) "a host without the vault's files starts an empty vault"
        # Closed.
        ++ want (env.SIGNUPS_ALLOWED == false) "anybody can sign up"
        ++ want (!(env ? SIGNUPS_DOMAINS_WHITELIST)) "a mail domain can sign up"
        ++ want (
          !(env ? ADMIN_TOKEN) && (env.DISABLE_ADMIN_TOKEN or false) == false && v.environmentFile == [ ]
        ) "the admin page can be open all the time"
        ++ want (
          unit.serviceConfig.EnvironmentFile == [
            (lib.head unit.serviceConfig.EnvironmentFile)
            "-${invite}/env"
          ]
        ) "Vaultwarden reads settings that this check does not see"
        ++ want (
          env.SHOW_PASSWORD_HINT == false && env.PASSWORD_HINTS_ALLOWED == false
        ) "password hints are shown"
        # Backed up.
        ++ want (
          (c.services.restic.backups.vault.timerConfig or null) != null
        ) "there is no backup, or nothing starts it";
      problems =
        lib.optional (
          lib.attrNames servers != lib.attrNames (lib.filterAttrs (_: h: lib.elem "vault" h.layers) hosts)
          || lib.length (lib.attrNames servers) != 1
        ) "there must be one vault server, from the vault layer"
        ++ lib.concatLists (lib.mapAttrsToList problemsOf servers);
      server = lib.head (lib.attrValues servers);
    in
    {
      # The settings above, then the real server with the real settings: it
      # must refuse a stranger who signs up, and have no admin page.
      checks.vault =
        if problems != [ ] then
          throw "vault:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          pkgs.runCommand "vault"
            {
              nativeBuildInputs = [
                (newest system)
                pkgs.curl
                pkgs.jq
              ];
              settings = lib.head server.config.systemd.services.vaultwarden.serviceConfig.EnvironmentFile;
            }
            ''
              bash ${./_tests/vault.sh} "$settings" ${minimum}
              touch $out
            '';
    };

  nixos.modules.vault =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      package = newest pkgs.stdenv.hostPlatform.system;
      inviter = pkgs.writeShellApplication {
        name = "vault-invite";
        runtimeInputs = [
          config.systemd.package
          pkgs.coreutils
          pkgs.curl
          pkgs.jq
          pkgs.libargon2
          pkgs.openssl
        ];
        runtimeEnv = {
          DIR = invite;
          SERVER = "http://${address}:${toString port}";
          SITE = config.services.vaultwarden.config.DOMAIN;
        };
        text = builtins.readFile ./vault-invite.sh;
      };
    in
    {
      services.vaultwarden = {
        enable = true;
        # The binary that the public cache holds. The NixOS module calls
        # `override` to choose the database, and with this host's older module
        # that would compile the same server again.
        package = package // {
          override = _: package;
        };
        webVaultPackage = package.webvault;
        config = {
          DOMAIN = "https://${name}.hummingbird-lake.ts.net";
          ROCKET_ADDRESS = address;
          ROCKET_PORT = port;
          # The tailnet proxy says who asks; the limit on wrong passwords
          # counts by that address. Nobody else may say it.
          IP_HEADER = "X-Real-IP";
          IP_HEADER_TRUSTED_PROXIES = address;
          SIGNUPS_ALLOWED = false;
          INVITATIONS_ALLOWED = true;
          SHOW_PASSWORD_HINT = false;
          PASSWORD_HINTS_ALLOWED = false;
          LOG_LEVEL = "warn";
        };
      };
      # Only `vault-invite` makes this file, and it is gone after a restart.
      systemd.services.vaultwarden = {
        serviceConfig.EnvironmentFile = lib.mkAfter [ "-${invite}/env" ];
        unitConfig.ConditionPathExists = database;
      };
      systemd.services."tsnet-proxy-${name}".unitConfig.ConditionPathExists = identityFile;

      mountainous.tailnetNames.${name} = {
        description = "Password vault tailnet proxy";
        backend = "http://${address}:${toString port}";
        after = [ "vaultwarden.service" ];
      };

      environment.systemPackages = [ inviter ];
    };
}
