# Google Voice in Matrix: mautrix-gvoice as an appservice of the host's
# Synapse (modules/matrix.nix). The bridge bot is @gvoicebot:<server>; each
# Google Voice contact is a ghost, @gvoice_<id>:<server>.
#
# Only the Matrix admin (simon) may use it: bridge.permissions names that one
# user as admin and nobody else. Logins go through the provisioning API,
# which Sennit finds in the client well-known as `gvoice` and reaches at
# https://matrix.<tailnet>/_sennit/bridges/gvoice/ (modules/matrix-router.nix),
# or through the bot's chat (`login`). Both take Google cookies from a
# signed-in voice.google.com session; see docs.mau.fi/bridges/go/gvoice.
#
# State is in PostgreSQL (database mautrix-gvoice, over the Unix socket), so
# the bridge itself keeps no files. Its config and both registrations are
# sops templates, rendered at activation from random tokens in the host's
# sops file:
#   matrix-gvoice-as-token, matrix-gvoice-hs-token   the appservice pair
#   matrix-gvoice-pickle-key                          encrypts the bot's Olm store in the database
#   matrix-gvoice-provisioning-secret                 the provisioning API's own secret (unused by clients)
# Never change the pickle key: the bot's encryption state is lost with it.
#
# Electron is not on PATH, as in upstream's Docker image. The bridge uses it
# only to sign outgoing texts; on Yari it crashes headless and cannot load the
# page upstream's script needs, so sends go unsigned and Google may rate-limit
# them (a 429 the bridge reports in the room).
{ inputs, self, ... }:
let
  port = 29338;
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
            synapse = c.services.matrix-synapse.settings;
            matrix = c.mountainous.features.matrix;
            tpl = c.sops.templates;
            ph = c.sops.placeholder;
            settings = builtins.fromJSON tpl."mautrix-gvoice-config.yaml".content;
            reg = builtins.fromJSON tpl."mautrix-gvoice-registration.yaml".content;
            unit = c.systemd.services.mautrix-gvoice;
            admin = "@${matrix.admin}:${synapse.server_name}";
            wellKnown = synapse.extra_well_known_client_content."com.bostrot.sennit.bridges" or { };
            url = "http://127.0.0.1:${toString port}";
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          lib.optionals (c.systemd.services ? mautrix-gvoice) (
            want (lib.elem tpl."mautrix-gvoice-registration.yaml".path synapse.app_service_config_files) "Synapse does not load the gvoice registration"
            ++ want (lib.elem tpl."matrix-doublepuppet-registration.yaml".path synapse.app_service_config_files) "Synapse does not load the double-puppet registration"
            ++ want (reg.url == url && settings.appservice.address == url) "the registration and the bridge disagree on its address"
            ++ want (settings.appservice.hostname == "127.0.0.1") "the bridge listens beyond loopback"
            ++ want (
              reg.as_token == ph.matrix-gvoice-as-token
              && settings.appservice.as_token == ph.matrix-gvoice-as-token
              && reg.hs_token == ph.matrix-gvoice-hs-token
              && settings.appservice.hs_token == ph.matrix-gvoice-hs-token
            ) "the appservice tokens are not the sops pair"
            ++ want (
              settings.appservice.bot.username == "gvoicebot"
              && lib.any (
                n: n.regex == "^@gvoicebot:${lib.escapeRegex synapse.server_name}$" && n.exclusive
              ) reg.namespaces.users
              && lib.any (
                n: n.regex == "^@gvoice_.*:${lib.escapeRegex synapse.server_name}$" && n.exclusive
              ) reg.namespaces.users
            ) "the registration does not claim the bot and the ghosts"
            ++ want (settings.bridge.permissions == { ${admin} = "admin"; }) "someone besides ${admin} may use the bridge"
            ++ want settings.provisioning.allow_matrix_auth "the provisioning API refuses Matrix tokens (Sennit)"
            ++ want (settings.provisioning.shared_secret == ph.matrix-gvoice-provisioning-secret) "the provisioning secret is not from sops"
            ++ want (settings.encryption.pickle_key == ph.matrix-gvoice-pickle-key) "the pickle key is not from sops"
            ++ want (
              settings.double_puppet.secrets.${synapse.server_name} or "" == matrix.doublePuppetSecret
            ) "no double puppeting"
            ++ want (lib.hasPrefix "postgres:///mautrix-gvoice?host=/run/postgresql" settings.database.uri) "the bridge does not use the local PostgreSQL"
            ++ want ((matrix.bridges.gvoice.provisioning or "") == url) "the router does not send /_sennit/bridges/gvoice to the bridge"
            ++ want (
              (wellKnown.gvoice or "") == "https://${matrix.tailnetName}.hummingbird-lake.ts.net/_sennit/bridges/gvoice"
            ) "the client well-known does not list gvoice for Sennit"
            ++ want (lib.hasInfix " -n" unit.serviceConfig.ExecStart) "the bridge may rewrite its rendered config"
          )
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-gvoice = pkgs.callPackage ../packages/mautrix-gvoice {
        src = inputs.mautrix-gvoice-src;
      };
      checks.matrix-gvoice =
        if problems == [ ] then
          pkgs.runCommand "matrix-gvoice" { } "touch $out"
        else
          throw "matrix-gvoice:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-gvoice =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      matrix = config.mountainous.features.matrix;
      server = config.services.matrix-synapse.settings.server_name;
      ph = config.sops.placeholder;
      hostSecrets = ../secrets/hosts/${config.networking.hostName}.yaml;
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.mautrix-gvoice;
      url = "http://127.0.0.1:${toString port}";
      secret = {
        sopsFile = hostSecrets;
        mode = "0400";
      };

      # Partial config: the bridge fills every other key from its built-in
      # example at start, in memory (-n: it never writes the file back).
      settings = {
        network = {
          displayname_template = "{{ or .Contact.Name .Name }}";
          initial_thread_sync_count = 20;
        };
        bridge = {
          command_prefix = "!gv";
          permissions.${"@${matrix.admin}:${server}"} = "admin";
          relay.enabled = false;
        };
        database = {
          type = "postgres";
          uri = "postgres:///mautrix-gvoice?host=/run/postgresql&sslmode=disable";
          max_open_conns = 5;
          max_idle_conns = 1;
        };
        homeserver = {
          address = "http://127.0.0.1:${toString matrix.port}";
          domain = server;
          software = "standard";
        };
        appservice = {
          address = url;
          public_address = "https://${matrix.tailnetName}.hummingbird-lake.ts.net";
          hostname = "127.0.0.1";
          inherit port;
          id = "gvoice";
          bot = {
            username = "gvoicebot";
            displayname = "Google Voice bridge bot";
          };
          ephemeral_events = true;
          as_token = ph.matrix-gvoice-as-token;
          hs_token = ph.matrix-gvoice-hs-token;
          username_template = "gvoice_{{.}}";
        };
        matrix = {
          message_status_events = true;
          # Federation is off on this server.
          federate_rooms = false;
        };
        provisioning = {
          shared_secret = ph.matrix-gvoice-provisioning-secret;
          allow_matrix_auth = true;
          debug_endpoints = false;
        };
        backfill = {
          enabled = true;
          max_initial_messages = 50;
          max_catchup_messages = 500;
        };
        double_puppet = {
          servers = { };
          allow_discovery = false;
          secrets.${server} = matrix.doublePuppetSecret;
        };
        # Sennit encrypts; new portals start encrypted, and a client that
        # does not can still talk to the bridge (require = false).
        encryption = {
          allow = true;
          default = true;
          require = false;
          appservice = false;
          pickle_key = ph.matrix-gvoice-pickle-key;
        };
        logging = {
          min_level = "info";
          writers = [
            {
              type = "stdout";
              format = "pretty";
              time_format = " ";
            }
          ];
        };
      };

      registration = {
        id = "gvoice";
        inherit url;
        as_token = ph.matrix-gvoice-as-token;
        hs_token = ph.matrix-gvoice-hs-token;
        sender_localpart = "gvoice-sender";
        rate_limited = false;
        "de.sorunome.msc2409.push_ephemeral" = true;
        receive_ephemeral = true;
        namespaces = {
          users = [
            {
              regex = "^@gvoicebot:${lib.escapeRegex server}$";
              exclusive = true;
            }
            {
              regex = "^@gvoice_.*:${lib.escapeRegex server}$";
              exclusive = true;
            }
          ];
          rooms = [ ];
          aliases = [ ];
        };
      };
      config' = config.sops.templates."mautrix-gvoice-config.yaml".path;
    in
    {
      sops.secrets = {
        matrix-gvoice-as-token = secret;
        matrix-gvoice-hs-token = secret;
        matrix-gvoice-pickle-key = secret;
        matrix-gvoice-provisioning-secret = secret;
      };
      # JSON is YAML; the bridge and Synapse read either.
      sops.templates = {
        "mautrix-gvoice-config.yaml" = {
          owner = "mautrix-gvoice";
          group = "mautrix-gvoice";
          mode = "0400";
          restartUnits = [ "mautrix-gvoice.service" ];
          content = builtins.toJSON settings;
        };
        "mautrix-gvoice-registration.yaml" = {
          owner = "matrix-synapse";
          group = "matrix-synapse";
          mode = "0400";
          restartUnits = [ "matrix-synapse.service" ];
          content = builtins.toJSON registration;
        };
      };

      services.matrix-synapse.settings.app_service_config_files = [
        config.sops.templates."mautrix-gvoice-registration.yaml".path
      ];

      services.postgresql = {
        ensureDatabases = [ "mautrix-gvoice" ];
        ensureUsers = [
          {
            name = "mautrix-gvoice";
            ensureDBOwnership = true;
          }
        ];
      };

      mountainous.features.matrix.bridges.gvoice.provisioning = url;

      users.users.mautrix-gvoice = {
        isSystemUser = true;
        group = "mautrix-gvoice";
        description = "mautrix-gvoice bridge";
      };
      users.groups.mautrix-gvoice = { };

      systemd.services.mautrix-gvoice = {
        description = "mautrix-gvoice, the Matrix-Google Voice bridge";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        requires = [ "postgresql.service" ];
        after = [
          "network-online.target"
          "postgresql.service"
          # The database and its owner exist only after this.
          "postgresql-setup.service"
          "matrix-synapse.service"
        ];
        # ffmpeg converts voicemail audio and media.
        path = [ pkgs.ffmpeg-headless ];
        serviceConfig = {
          User = "mautrix-gvoice";
          Group = "mautrix-gvoice";
          RuntimeDirectory = "mautrix-gvoice";
          WorkingDirectory = "/run/mautrix-gvoice";
          ExecStart = "${lib.getExe package} -c ${config'} -r /run/mautrix-gvoice/registration.yaml -n";
          Restart = "on-failure";
          RestartSec = "30s";
          # OpenClaw comes first on this host, as for Synapse.
          CPUWeight = lib.mkDefault 50;
          IOWeight = lib.mkDefault 50;
          MemoryHigh = lib.mkDefault "384M";
          MemoryMax = lib.mkDefault "512M";
          CapabilityBoundingSet = "";
          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectSystem = "strict";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [ "@system-service" ];
          UMask = "0077";
        };
      };
    };
}
