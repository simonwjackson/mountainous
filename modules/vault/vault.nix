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
      # With stand-ins (vault-keeper.nix) no unit of its own runs the server.
      servers = lib.filterAttrs (
        h: _: lib.elem "vault" (hosts.${h}.layers or [ ])
      ) self.nixosConfigurations;
      plain = lib.filterAttrs (_: s: s.config.services.vaultwarden.enable) self.nixosConfigurations;
      keepers = lib.filterAttrs (
        _: s: (s.config.mountainous or { }) ? vaultKeepers.vault
      ) self.nixosConfigurations;
      keeperSettings =
        s:
        builtins.fromJSON (
          builtins.unsafeDiscardStringContext s.config.mountainous.vaultKeeperSettings.vault.text
        );
      keeperProblems =
        host: s:
        let
          c = s.config;
          k = c.mountainous.vaultKeepers.vault;
          env = (keeperSettings s).Server.Env;
          interfaces = c.networking.firewall.interfaces;
          opened =
            c.networking.firewall.allowedTCPPorts
            ++ lib.concatMap (i: i.allowedTCPPorts) (lib.attrValues interfaces);
          backends = map (n: n.backend) (lib.attrValues (c.mountainous.tailnetNames or { }));
          want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
        in
        want (
          !c.services.vaultwarden.enable && !(c.systemd.services ? vaultwarden)
        ) "the plain server runs beside the keeper"
        ++ want (
          !(c.mountainous.tailnetNames or { } ? ${name}) && !(c.systemd.services ? "tsnet-proxy-${name}")
        ) "the old proxy still has the vault's name"
        ++ want (
          !(lib.any (lib.hasInfix ":${toString k.port}") backends)
        ) "a tailnet name leads past the keeper's gate"
        ++ want (!(lib.elem k.port opened)) "the firewall opens Vaultwarden's port"
        ++ want (
          !(lib.elem k.peerPort c.networking.firewall.allowedTCPPorts)
          &&
            lib.attrNames (lib.filterAttrs (_: i: lib.elem k.peerPort i.allowedTCPPorts) interfaces)
            == [ c.mountainous.vaultVoters.interface ]
        ) "the copies' port is open to more than the tailnet"
        ++ want (lib.versionAtLeast k.package.version minimum) "Vaultwarden is older than ${minimum}"
        ++ want (k.alertPrefix == "") "its alerts say that they are a test"
        ++ want (k.plain == "") "it answers at a plain address"
        ++ want (env.SIGNUPS_ALLOWED == "false") "anybody can sign up"
        ++ want (
          !(env ? SIGNUPS_DOMAINS_WHITELIST) && !(env ? ADMIN_TOKEN) && !(env ? DISABLE_ADMIN_TOKEN)
        ) "sign-up or the admin page can be open"
        ++ want (
          env.SHOW_PASSWORD_HINT == "false" && env.PASSWORD_HINTS_ALLOWED == "false"
        ) "password hints are shown"
        ++ want (lib.elem "vault-keeper-vault.service" c.mountainous.switch.units) "a switch does not look whether the keeper runs";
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
        lib.optional (lib.length (lib.attrNames servers) != 1) "there must be one host with the vault layer"
        ++ (
          if keepers == { } then
            lib.optional (
              lib.attrNames plain != lib.attrNames servers
            ) "the vault layer does not run the server"
            ++ lib.concatLists (lib.mapAttrsToList problemsOf servers)
          else
            lib.optional (plain != { }) "a plain server runs beside the keepers"
            ++ lib.optional (
              !(lib.all (h: keepers ? ${h}) (lib.attrNames servers))
            ) "the host that sends the backup has no copy of its own"
            ++ lib.concatLists (lib.mapAttrsToList keeperProblems keepers)
        );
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
              settings =
                if keepers == { } then
                  lib.head server.config.systemd.services.vaultwarden.serviceConfig.EnvironmentFile
                else
                  pkgs.writeText "vault.env" (
                    lib.concatLines (
                      lib.mapAttrsToList (n: v: "${n}=${v}") (
                        (keeperSettings server).Server.Env
                        // {
                          ROCKET_ADDRESS = address;
                          ROCKET_PORT = toString port;
                          WEB_VAULT_FOLDER = "${server.config.mountainous.vaultKeepers.vault.package.webvault}/share/vaultwarden/vault";
                        }
                      )
                    )
                  );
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
      # With stand-ins (vault-keeper.nix) a keeper runs the server, on this machine or
      # on another one. What stays here is the backup.
      kept = config.mountainous ? vaultKeepers.vault;
      inviter = import ./_lib/invite.nix {
        inherit pkgs;
        name = "vault-invite";
        folder = invite;
        server = "http://${address}:${toString port}";
        site = config.services.vaultwarden.config.DOMAIN;
        restart = "systemctl restart vaultwarden.service";
        inputs = [ config.systemd.package ];
      };
    in
    {
      services.vaultwarden = {
        enable = !kept;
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
      systemd.services.vaultwarden = lib.mkIf (!kept) {
        serviceConfig.EnvironmentFile = lib.mkAfter [ "-${invite}/env" ];
        unitConfig.ConditionPathExists = database;
      };
      systemd.services."tsnet-proxy-${name}" = lib.mkIf (!kept) {
        unitConfig.ConditionPathExists = identityFile;
      };
      # The way back to a plain server gives them the files before they run.
      users.users = lib.mkIf kept {
        vaultwarden = {
          isSystemUser = true;
          group = "vaultwarden";
        };
        tsnet-proxy = {
          isSystemUser = true;
          group = "tsnet-proxy";
        };
      };
      users.groups = lib.mkIf kept {
        vaultwarden = { };
        tsnet-proxy = { };
      };

      mountainous.tailnetNames = lib.mkIf (!kept) {
        ${name} = {
          description = "Password vault tailnet proxy";
          backend = "http://${address}:${toString port}";
          after = [ "vaultwarden.service" ];
        };
      };

      # A keeper brings its own.
      environment.systemPackages = lib.optional config.services.vaultwarden.enable inviter;
    };
}
