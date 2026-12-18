# Telegram in Matrix: mautrix-telegram (the Go, bridgev2 rewrite) as an
# appservice of the host's Synapse (modules/matrix.nix). The bridge bot is
# @telegrambot:<server>, the name Sennit probes for; each Telegram user is a
# ghost, @telegram_<id>:<server>.
#
# Only the Matrix admin (simon) may use it: bridge.permissions names that one
# user as admin and nobody else. Logins go through the provisioning API,
# which Sennit finds in the client well-known as `telegram` and reaches at
# https://matrix.<tailnet>/_sennit/bridges/telegram/ (modules/matrix-router.nix),
# or through the bot's chat (`login`). Telegram sign-in is a QR code or a
# phone number with its code (and the 2FA password when the account has one).
#
# State is in PostgreSQL (database mautrix-telegram, over the Unix socket),
# so the bridge itself keeps no files. Its config and both registrations are
# sops templates, rendered at activation from values in the host's sops file:
#   matrix-telegram-as-token, matrix-telegram-hs-token   the appservice pair (random)
#   matrix-telegram-pickle-key                            encrypts the bot's Olm store in the database (random)
#   matrix-telegram-provisioning-secret                   the provisioning API's own secret (random, unused by clients)
#   matrix-telegram-api-id, matrix-telegram-api-hash      Simon's Telegram app, from https://my.telegram.org/apps
# Never change the pickle key: the bot's encryption state is lost with it.
#
# The bridge has no usable default Telegram app: it refuses to start without
# an api_id or with the example api_hash. The unit's ExecCondition guards
# that: when the sops values do not look real (an api_id of digits, an
# api_hash of 32 hex digits), it skips the start, and the unit stays
# inactive, not failed. A new host gets the two keys with `sops set` and a
# redeploy; the changed config restarts the unit.
{ inputs, self, ... }:
let
  port = 29317;

  # Exits 0 when both files hold real-looking Telegram app values, 1 (skip
  # the start) otherwise. checks.matrix-telegram runs it on samples.
  credentialsGate =
    pkgs:
    pkgs.writeShellScript "mautrix-telegram-credentials" ''
      if ${pkgs.gnugrep}/bin/grep -Eqx '[1-9][0-9]{0,11}' "$1" 2>/dev/null \
        && ${pkgs.gnugrep}/bin/grep -Eqx '[0-9a-f]{32}' "$2" 2>/dev/null; then
        exit 0
      fi
      echo "no Telegram api_id/api_hash in sops (matrix-telegram-api-id, matrix-telegram-api-hash); not starting"
      exit 1
    '';
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      gate = credentialsGate pkgs;
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            synapse = c.services.matrix-synapse.settings;
            matrix = c.mountainous.features.matrix;
            tpl = c.sops.templates;
            ph = c.sops.placeholder;
            secrets = c.sops.secrets;
            raw = tpl."mautrix-telegram-config.yaml".content;
            # The bare api_id placeholder is not JSON until sops renders it.
            apiId = ph.matrix-telegram-api-id;
            settings = builtins.fromJSON (
              builtins.replaceStrings [ ":${apiId}," ] [ ":${builtins.toJSON apiId}," ] raw
            );
            reg = builtins.fromJSON tpl."mautrix-telegram-registration.yaml".content;
            unit = c.systemd.services.mautrix-telegram;
            admin = "@${matrix.admin}:${synapse.server_name}";
            wellKnown = synapse.extra_well_known_client_content."com.bostrot.sennit.bridges" or { };
            url = "http://127.0.0.1:${toString port}";
            condition = toString (unit.serviceConfig.ExecCondition or "");
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          lib.optionals (c.systemd.services ? mautrix-telegram) (
            want (lib.elem tpl."mautrix-telegram-registration.yaml".path synapse.app_service_config_files) "Synapse does not load the telegram registration"
            ++ want (lib.elem tpl."matrix-doublepuppet-registration.yaml".path synapse.app_service_config_files) "Synapse does not load the double-puppet registration"
            ++ want (reg.url == url && settings.appservice.address == url) "the registration and the bridge disagree on its address"
            ++ want (settings.appservice.hostname == "127.0.0.1") "the bridge listens beyond loopback"
            ++ want (
              reg.as_token == ph.matrix-telegram-as-token
              && settings.appservice.as_token == ph.matrix-telegram-as-token
              && reg.hs_token == ph.matrix-telegram-hs-token
              && settings.appservice.hs_token == ph.matrix-telegram-hs-token
            ) "the appservice tokens are not the sops pair"
            ++ want (
              settings.appservice.bot.username == "telegrambot"
              && lib.any (
                n: n.regex == "^@telegrambot:${lib.escapeRegex synapse.server_name}$" && n.exclusive
              ) reg.namespaces.users
              && lib.any (
                n: n.regex == "^@telegram_.*:${lib.escapeRegex synapse.server_name}$" && n.exclusive
              ) reg.namespaces.users
            ) "the registration does not claim the bot (@telegrambot, as Sennit probes) and the ghosts"
            ++ want (settings.bridge.permissions == { ${admin} = "admin"; }) "someone besides ${admin} may use the bridge"
            ++ want settings.provisioning.allow_matrix_auth "the provisioning API refuses Matrix tokens (Sennit)"
            ++ want (settings.provisioning.shared_secret == ph.matrix-telegram-provisioning-secret) "the provisioning secret is not from sops"
            ++ want (settings.encryption.pickle_key == ph.matrix-telegram-pickle-key) "the pickle key is not from sops"
            ++ want (settings.encryption.allow && settings.encryption.default) "new portals are not encrypted"
            # api_id is an integer: the placeholder must render bare, not quoted.
            ++ want (
              lib.hasInfix ''"api_id":${apiId},'' raw
              && settings.network.api_id == apiId
              && settings.network.api_hash == ph.matrix-telegram-api-hash
            ) "the Telegram api_id/api_hash are not the sops values (api_id unquoted)"
            ++ want (
              settings.double_puppet.secrets.${synapse.server_name} or "" == matrix.doublePuppetSecret
            ) "no double puppeting"
            ++ want (lib.hasPrefix "postgres:///mautrix-telegram?host=/run/postgresql" settings.database.uri) "the bridge does not use the local PostgreSQL"
            ++ want ((matrix.bridges.telegram.provisioning or "") == url) "the router does not send /_sennit/bridges/telegram to the bridge"
            ++ want (
              (wellKnown.telegram or "") == "https://${matrix.tailnetName}.hummingbird-lake.ts.net/_sennit/bridges/telegram"
            ) "the client well-known does not list telegram for Sennit"
            ++ want (lib.hasInfix " -n" unit.serviceConfig.ExecStart) "the bridge may rewrite its rendered config"
            ++ want (
              condition
              == "${credentialsGate system.pkgs} ${secrets.matrix-telegram-api-id.path} ${secrets.matrix-telegram-api-hash.path}"
            ) "the unit does not wait for the Telegram app values (ExecCondition)"
            ++ want (
              secrets.matrix-telegram-api-id.owner == "mautrix-telegram"
              && secrets.matrix-telegram-api-hash.owner == "mautrix-telegram"
            ) "the ExecCondition cannot read the Telegram app values"
          )
        ) self.nixosConfigurations
      );
    in
    {
      packages.mautrix-telegram = pkgs.callPackage ../packages/mautrix-telegram {
        src = inputs.mautrix-telegram-src;
      };
      # The evaluated wiring above, then the credentials gate on samples: the
      # placeholders skip the start, real-looking values let it start.
      checks.matrix-telegram =
        if problems == [ ] then
          pkgs.runCommand "matrix-telegram" { } ''
            cd $TMPDIR
            run() { printf '%s' "$1" > id; printf '%s' "$2" > hash; ${gate} id hash >/dev/null; }
            expect() { if run "$2" "$3"; then got=0; else got=$?; fi
              [ "$got" = "$1" ] || { echo "gate($2, $3) exited $got, want $1"; exit 1; }; }
            expect 1 0 unset
            expect 1 12345 tjyd5yge35lbodk1xwzw2jstp90k55qz
            expect 1 "" ""
            expect 1 12345 0123456789abcdef0123456789abcdeX
            expect 1 abc 0123456789abcdef0123456789abcdef
            expect 0 12345 0123456789abcdef0123456789abcdef
            expect 0 "$(printf '12345\n')" "$(printf '0123456789abcdef0123456789abcdef\n')"
            ${gate} missing-id missing-hash >/dev/null && { echo "gate passed with no files"; exit 1; }
            touch $out
          ''
        else
          throw "matrix-telegram:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.matrix-telegram =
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
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.mautrix-telegram;
      url = "http://127.0.0.1:${toString port}";
      secret = {
        sopsFile = hostSecrets;
        mode = "0400";
      };
      # Read by the unit's ExecCondition, which runs as the bridge user.
      appSecret = secret // {
        owner = "mautrix-telegram";
        group = "mautrix-telegram";
        restartUnits = [ "mautrix-telegram.service" ];
      };

      # Partial config: the bridge fills every other key from its built-in
      # example at start, in memory (-n: it never writes the file back).
      settings = {
        network = {
          api_id = ph.matrix-telegram-api-id;
          api_hash = ph.matrix-telegram-api-hash;
          device_info = {
            device_model = "mautrix-telegram (${config.networking.hostName})";
            app_version = "auto";
          };
          animated_sticker.target = "gif";
          sync = {
            update_limit = 100;
            create_limit = 15;
            direct_chats = true;
          };
        };
        bridge = {
          command_prefix = "!tg";
          permissions.${"@${matrix.admin}:${server}"} = "admin";
          relay.enabled = false;
        };
        database = {
          type = "postgres";
          uri = "postgres:///mautrix-telegram?host=/run/postgresql&sslmode=disable";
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
          id = "telegram";
          bot = {
            username = "telegrambot";
            displayname = "Telegram bridge bot";
          };
          ephemeral_events = true;
          as_token = ph.matrix-telegram-as-token;
          hs_token = ph.matrix-telegram-hs-token;
          username_template = "telegram_{{.}}";
        };
        matrix = {
          message_status_events = true;
          # Federation is off on this server.
          federate_rooms = false;
        };
        provisioning = {
          shared_secret = ph.matrix-telegram-provisioning-secret;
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
          pickle_key = ph.matrix-telegram-pickle-key;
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
        id = "telegram";
        inherit url;
        as_token = ph.matrix-telegram-as-token;
        hs_token = ph.matrix-telegram-hs-token;
        sender_localpart = "telegram-sender";
        rate_limited = false;
        "de.sorunome.msc2409.push_ephemeral" = true;
        receive_ephemeral = true;
        namespaces = {
          users = [
            {
              regex = "^@telegrambot:${lib.escapeRegex server}$";
              exclusive = true;
            }
            {
              regex = "^@telegram_.*:${lib.escapeRegex server}$";
              exclusive = true;
            }
          ];
          rooms = [ ];
          aliases = [ ];
        };
      };
      config' = config.sops.templates."mautrix-telegram-config.yaml".path;
      # api_id is an integer in the bridge's config: drop the quotes around
      # its placeholder so the rendered value is a YAML number.
      apiId = ph.matrix-telegram-api-id;
      content = builtins.replaceStrings [ (builtins.toJSON apiId) ] [ apiId ] (builtins.toJSON settings);
    in
    {
      sops.secrets = {
        matrix-telegram-as-token = secret;
        matrix-telegram-hs-token = secret;
        matrix-telegram-pickle-key = secret;
        matrix-telegram-provisioning-secret = secret;
        matrix-telegram-api-id = appSecret;
        matrix-telegram-api-hash = appSecret;
      };
      # JSON is YAML; the bridge and Synapse read either.
      sops.templates = {
        "mautrix-telegram-config.yaml" = {
          owner = "mautrix-telegram";
          group = "mautrix-telegram";
          mode = "0400";
          restartUnits = [ "mautrix-telegram.service" ];
          inherit content;
        };
        "mautrix-telegram-registration.yaml" = {
          owner = "matrix-synapse";
          group = "matrix-synapse";
          mode = "0400";
          restartUnits = [ "matrix-synapse.service" ];
          content = builtins.toJSON registration;
        };
      };

      services.matrix-synapse.settings.app_service_config_files = [
        config.sops.templates."mautrix-telegram-registration.yaml".path
      ];

      services.postgresql = {
        ensureDatabases = [ "mautrix-telegram" ];
        ensureUsers = [
          {
            name = "mautrix-telegram";
            ensureDBOwnership = true;
          }
        ];
      };

      mountainous.features.matrix.bridges.telegram.provisioning = url;

      users.users.mautrix-telegram = {
        isSystemUser = true;
        group = "mautrix-telegram";
        description = "mautrix-telegram bridge";
      };
      users.groups.mautrix-telegram = { };

      systemd.services.mautrix-telegram = {
        description = "mautrix-telegram, the Matrix-Telegram bridge";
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
        # ffmpeg converts media and video stickers; lottieconverter converts
        # animated stickers to GIF.
        path = [
          pkgs.ffmpeg-headless
          pkgs.lottieconverter
        ];
        serviceConfig = {
          User = "mautrix-telegram";
          Group = "mautrix-telegram";
          RuntimeDirectory = "mautrix-telegram";
          WorkingDirectory = "/run/mautrix-telegram";
          # No Telegram app values yet: skip the start (inactive, not failed).
          ExecCondition = "${credentialsGate pkgs} ${config.sops.secrets.matrix-telegram-api-id.path} ${config.sops.secrets.matrix-telegram-api-hash.path}";
          ExecStart = "${lib.getExe package} -c ${config'} -r /run/mautrix-telegram/registration.yaml -n";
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
