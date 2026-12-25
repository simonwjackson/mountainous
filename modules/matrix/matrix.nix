# Matrix: a Synapse homeserver for one person, on the tailnet only.
#
#   https://matrix.<tailnet>   the client API (the URL a client asks for)
#
# Synapse listens on loopback; its tailnet name is the only way in. The name
# points at the Matrix router (modules/matrix/matrix-router.nix), which also serves
# the bridges' provisioning APIs under the same URL. No port
# opens on the host firewall, and federation is off: no federation listener,
# an empty federation allow-list and no trusted key servers. The server name
# is the tailnet name, so a user ID is @simon:matrix.<tailnet> and a client
# finds the server from the ID alone. A server name never changes: a public
# domain later means a new homeserver.
#
# Synapse keeps its state in PostgreSQL on the same host, over the Unix
# socket. The cluster is created with the C locale, which Synapse requires.
#
# Registration is closed. One admin account, `simon`, is made at start by
# matrix-synapse-admin-user from two secrets in the host's sops file:
#   matrix-registration-shared-secret   lets the admin API make accounts
#   matrix-simon-password               simon's login password
# The unit uses --exists-ok: a changed password secret does not change an
# account that exists. Change it in a client, then in sops.
#
# mautrix bridges are appservices (app_service_config_files), each in its own
# layer built with modules/matrix/_lib/matrix-bridge.nix: matrix-gvoice, matrix-telegram,
# matrix-signal, matrix-whatsapp, matrix-teams, matrix-discord, matrix-linkedin,
# matrix-instagram.
{ self, ... }:
let
  tailnet = "hummingbird-lake.ts.net";
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            cfg = c.mountainous.features.matrix;
            s = c.services.matrix-synapse.settings;
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
            resources = lib.concatMap (l: lib.concatMap (r: r.names) l.resources) s.listeners;
            binds = lib.concatMap (l: if l.bind_addresses == null then [ ] else l.bind_addresses) s.listeners;
            firewallPorts =
              c.networking.firewall.allowedTCPPorts
              ++ lib.concatMap (i: i.allowedTCPPorts) (lib.attrValues c.networking.firewall.interfaces);
            persisted = lib.concatMap (root: map (d: d.directory) root.directories) (
              lib.attrValues (c.environment.persistence or { })
            );
            tmpfsRoot = (c.fileSystems."/".fsType or null) == "tmpfs";
            names = c.mountainous.tailnetNames or { };
          in
          lib.optionals c.services.matrix-synapse.enable (
            want (lib.all (a: a == "127.0.0.1" || a == "::1") binds) "Synapse listens beyond loopback"
            ++ want (!(lib.elem "federation" resources)) "a Synapse listener serves federation"
            ++ want (s.federation_domain_whitelist == [ ]) "federation is allowed with some server"
            ++ want (s.trusted_key_servers == [ ]) "Synapse asks a key server outside the tailnet"
            ++ want (!s.enable_registration) "registration is open"
            ++ want (s.registration_shared_secret == null) "the registration secret is in the Nix store"
            ++ want (s.database.name == "psycopg2") "Synapse does not use PostgreSQL"
            ++ want (!c.services.postgresql.enableTCPIP) "PostgreSQL listens on TCP beyond loopback"
            ++ want (
              !(lib.elem cfg.port firewallPorts) && !(lib.elem 8448 firewallPorts)
            ) "the host firewall opens a Matrix port"
            ++ want (
              (names.${cfg.tailnetName}.backend or "") == "http://127.0.0.1:${toString cfg.routerPort}"
            ) "the client API's tailnet name does not point at the Matrix router"
            ++ want (s.server_name == "${cfg.tailnetName}.${tailnet}") "the server name is not the tailnet name"
            ++ want (
              s.public_baseurl == "https://${cfg.tailnetName}.${tailnet}/"
            ) "public_baseurl is not the tailnet URL"
            ++ want (
              !tmpfsRoot
              || (
                lib.elem c.services.matrix-synapse.dataDir persisted && lib.elem "/var/lib/postgresql" persisted
              )
            ) "Synapse or PostgreSQL state is not persisted on the tmpfs root"
          )
        ) self.nixosConfigurations
      );
    in
    {
      checks.matrix =
        if problems == [ ] then
          pkgs.runCommand "matrix" { } "touch $out"
        else
          throw "matrix:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix =
    {
      config,
      lib,
      options,
      ...
    }:
    let
      cfg = config.mountainous.features.matrix;
      synapse = config.services.matrix-synapse;
      secrets = config.sops.secrets;
      url = "http://127.0.0.1:${toString cfg.port}";
      hostSecrets = ../../secrets/hosts/${config.networking.hostName}.yaml;
    in
    {
      options.mountainous.features.matrix = {
        tailnetName = lib.mkOption {
          type = lib.types.strMatching "[a-z0-9-]+";
          default = "matrix";
          description = "Tailnet name of the client API. It is also the server name, which never changes.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 8008;
          description = "Loopback port of Synapse's client listener.";
        };
        admin = lib.mkOption {
          type = lib.types.strMatching "[a-z0-9._=/-]+";
          default = "simon";
          description = "Localpart of the admin account made at start.";
        };
      };

      config = lib.mkMerge [
        {
          sops.secrets = {
            matrix-registration-shared-secret = {
              sopsFile = hostSecrets;
              owner = "matrix-synapse";
              group = "matrix-synapse";
              mode = "0400";
              restartUnits = [ "matrix-synapse.service" ];
            };
            # Root reads it; the admin unit gets a copy as a credential.
            matrix-simon-password = {
              sopsFile = hostSecrets;
              mode = "0400";
            };
          };

          services.postgresql = {
            enable = true;
            # Synapse refuses a database whose collation is not C.
            initdbArgs = [
              "--locale=C"
              "--encoding=UTF8"
            ];
            ensureDatabases = [ "matrix-synapse" ];
            ensureUsers = [
              {
                name = "matrix-synapse";
                ensureDBOwnership = true;
              }
            ];
          };

          services.matrix-synapse = {
            enable = true;
            settings = {
              server_name = "${cfg.tailnetName}.${tailnet}";
              public_baseurl = "https://${cfg.tailnetName}.${tailnet}/";
              listeners = [
                {
                  port = cfg.port;
                  bind_addresses = [ "127.0.0.1" ];
                  type = "http";
                  tls = false;
                  x_forwarded = true;
                  resources = [
                    {
                      names = [ "client" ];
                      compress = true;
                    }
                  ];
                }
              ];
              enable_registration = false;
              registration_shared_secret_path = secrets.matrix-registration-shared-secret.path;
              # Federation off: no server is allowed, no key server asked.
              federation_domain_whitelist = [ ];
              trusted_key_servers = [ ];
              allow_public_rooms_over_federation = false;
              report_stats = false;
              url_preview_enabled = false;
              # A small cache: OpenClaw comes first on this host.
              caches.global_factor = lib.mkDefault 0.5;
              max_upload_size = lib.mkDefault "100M";
            };
          };

          # OpenClaw comes first: Synapse and its database take less CPU and
          # IO than the default share, and a hard memory ceiling.
          systemd.services.matrix-synapse.serviceConfig = {
            MemoryHigh = lib.mkDefault "1536M";
            MemoryMax = lib.mkDefault "2G";
            CPUWeight = lib.mkDefault 50;
            IOWeight = lib.mkDefault 50;
          };
          systemd.services.postgresql.serviceConfig = {
            MemoryHigh = lib.mkDefault "768M";
            MemoryMax = lib.mkDefault "1G";
            CPUWeight = lib.mkDefault 50;
            IOWeight = lib.mkDefault 50;
          };

          systemd.services.matrix-synapse-admin-user = {
            description = "Make the Matrix admin account";
            wantedBy = [ "multi-user.target" ];
            after = [ "matrix-synapse.service" ];
            requires = [ "matrix-synapse.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = "matrix-synapse";
              Group = "matrix-synapse";
              LoadCredential = [ "password:${secrets.matrix-simon-password.path}" ];
              # The config gives the shared secret's path; the secret is never
              # on a command line.
              ExecStart = lib.escapeShellArgs [
                "${synapse.package}/bin/register_new_matrix_user"
                "--config"
                "${synapse.configFile}"
                "--exists-ok"
                "--user"
                cfg.admin
                "--password-file"
                "%d/password"
                "--admin"
                url
              ];
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
            };
          };
        }

        # A tmpfs root forgets everything else at boot.
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
            [
              {
                directory = synapse.dataDir;
                user = "matrix-synapse";
                group = "matrix-synapse";
                mode = "0700";
              }
              {
                directory = "/var/lib/postgresql";
                user = "postgres";
                group = "postgres";
                mode = "0750";
              }
            ];
        })
      ];
    };
}
