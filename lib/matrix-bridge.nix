# One mautrix bridge (bridgev2) as an appservice of the host's Synapse
# (modules/matrix.nix). Each bridge layer (modules/matrix-<name>.nix) calls
# this with its spec and gets its NixOS module and the evaluated wiring
# problems for its check; only what differs per network lives in the layer.
#
#   bridge = import ../lib/matrix-bridge.nix { inherit self; } { name = "gvoice"; ... };
#   nixos.modules.matrix-gvoice = bridge.module;
#   problems = bridge.problems { inherit lib; } host system;
#
# The name is the network id that Sennit reads: the bridge's appservice id,
# its key under com.bostrot.sennit.bridges, its bot @<name>bot (the user
# Sennit probes for) and its ghosts @<name>_<id>. The unit, the system user
# and the PostgreSQL database are all mautrix-<name>; the package is
# self.packages.<system>.mautrix-<name>.
#
# Only the Matrix admin may use a bridge: bridge.permissions names that one
# user as admin and nobody else. Logins go through the provisioning API,
# which the router serves at https://matrix.<tailnet>/_sennit/bridges/<name>/
# (modules/matrix-router.nix), or through the bot's chat (`login`).
#
# State is in PostgreSQL (database mautrix-<name>, over the Unix socket), so
# the bridge itself keeps no files. Its config and registration are sops
# templates, rendered at activation from random values in the host's sops
# file:
#   matrix-<name>-as-token, matrix-<name>-hs-token   the appservice pair
#   matrix-<name>-pickle-key                         encrypts the bot's Olm store in the database
#   matrix-<name>-provisioning-secret                the provisioning API's own secret (unused by clients)
# Never change the pickle key: the bot's encryption state is lost with it.
# The bridge runs with -n and never writes its config back.
{ self }:
{
  # Network id, as above.
  name,
  # The network's name for people: "<title> bridge bot", "the Matrix-<title> bridge".
  title,
  # Loopback port of the bridge's HTTP listener (appservice and provisioning).
  port,
  # Prefix of the bot's commands in a portal room.
  commandPrefix,
  # The config's `network` section: { config, ph } -> attrs.
  network,
  # More sops secrets: { secret, unit } -> attrs. `secret` is the host file
  # and mode 0400; `unit` is mautrix-<name>.
  extraSecrets ? _: { },
  # Placeholders that render as bare YAML numbers, not strings: ph -> [ str ].
  unquoted ? _: [ ],
  # Programs on the unit's PATH: pkgs -> [ drv ].
  path ? _: [ ],
  # More serviceConfig, such as an ExecCondition: { config, pkgs } -> attrs.
  serviceConfig ? _: { },
}:
let
  unit = "mautrix-${name}";
  bot = "${name}bot";
  url = "http://127.0.0.1:${toString port}";
  configFile = "${unit}-config.yaml";
  registrationFile = "${unit}-registration.yaml";
  secretName = key: "matrix-${name}-${key}";
  # A quoted placeholder becomes bare, so sops renders a number.
  render = ph: json: builtins.replaceStrings (map builtins.toJSON (unquoted ph)) (unquoted ph) json;
  # The inverse, for the checks: quote the bare placeholders again.
  parse =
    ph: raw:
    builtins.fromJSON (
      builtins.replaceStrings (map (x: ":${x},") (unquoted ph)) (map (x: ":${builtins.toJSON x},") (
        unquoted ph
      )) raw
    );
in
{
  inherit
    name
    unit
    url
    port
    ;

  # The evaluated wiring of one host, as a list of problems (empty: fine).
  problems =
    { lib }:
    host: system:
    let
      c = system.config;
      synapse = c.services.matrix-synapse.settings;
      matrix = c.mountainous.features.matrix;
      tpl = c.sops.templates;
      ph = c.sops.placeholder;
      settings = parse ph tpl.${configFile}.content;
      reg = builtins.fromJSON tpl.${registrationFile}.content;
      svc = c.systemd.services.${unit};
      admin = "@${matrix.admin}:${synapse.server_name}";
      wellKnown = synapse.extra_well_known_client_content."com.bostrot.sennit.bridges" or { };
      server = lib.escapeRegex synapse.server_name;
      token = key: ph.${secretName key};
      want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
    in
    lib.optionals (c.systemd.services ? ${unit}) (
      want (lib.elem tpl.${registrationFile}.path
        synapse.app_service_config_files
      ) "Synapse does not load the ${name} registration"
      ++ want (lib.elem tpl."matrix-doublepuppet-registration.yaml".path
        synapse.app_service_config_files
      ) "Synapse does not load the double-puppet registration"
      ++ want (
        reg.id == name && settings.appservice.id == name
      ) "the appservice id is not the network id ${name}"
      ++ want (
        reg.url == url && settings.appservice.address == url
      ) "the registration and the bridge disagree on its address"
      ++ want (settings.appservice.hostname == "127.0.0.1") "the bridge listens beyond loopback"
      ++ want (
        reg.as_token == token "as-token"
        && settings.appservice.as_token == token "as-token"
        && reg.hs_token == token "hs-token"
        && settings.appservice.hs_token == token "hs-token"
      ) "the appservice tokens are not the sops pair"
      ++ want (
        settings.appservice.bot.username == bot
        && lib.any (n: n.regex == "^@${bot}:${server}$" && n.exclusive) reg.namespaces.users
        && lib.any (n: n.regex == "^@${name}_.*:${server}$" && n.exclusive) reg.namespaces.users
      ) "the registration does not claim the bot (@${bot}, as Sennit probes) and the ghosts"
      ++ want (
        settings.bridge.permissions == { ${admin} = "admin"; }
      ) "someone besides ${admin} may use the bridge"
      ++ want settings.provisioning.allow_matrix_auth "the provisioning API refuses Matrix tokens (Sennit)"
      ++ want (
        settings.provisioning.shared_secret == token "provisioning-secret"
      ) "the provisioning secret is not from sops"
      ++ want (settings.encryption.pickle_key == token "pickle-key") "the pickle key is not from sops"
      ++ want (settings.encryption.allow && settings.encryption.default) "new portals are not encrypted"
      ++ want (
        settings.double_puppet.secrets.${synapse.server_name} or "" == matrix.doublePuppetSecret
      ) "no double puppeting"
      ++ want (lib.hasPrefix "postgres:///${unit}?host=/run/postgresql" settings.database.uri) "the bridge does not use the local PostgreSQL"
      ++ want (lib.elem unit c.services.postgresql.ensureDatabases) "PostgreSQL does not make the ${unit} database"
      ++ want (
        (matrix.bridges.${name}.provisioning or "") == url
      ) "the router does not send /_sennit/bridges/${name} to the bridge"
      ++ want (
        (wellKnown.${name} or "")
        == "https://${matrix.tailnetName}.hummingbird-lake.ts.net/_sennit/bridges/${name}"
      ) "the client well-known does not list ${name} for Sennit"
      ++ want (lib.hasInfix " -n" svc.serviceConfig.ExecStart) "the bridge may rewrite its rendered config"
    );

  module =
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
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.${unit};
      secret = {
        sopsFile = hostSecrets;
        mode = "0400";
      };

      # Partial config: the bridge fills every other key from its built-in
      # example at start, in memory (-n: it never writes the file back).
      settings = {
        network = network { inherit config ph; };
        bridge = {
          command_prefix = commandPrefix;
          permissions.${"@${matrix.admin}:${server}"} = "admin";
          relay.enabled = false;
        };
        database = {
          type = "postgres";
          uri = "postgres:///${unit}?host=/run/postgresql&sslmode=disable";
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
          id = name;
          bot = {
            username = bot;
            displayname = "${title} bridge bot";
          };
          ephemeral_events = true;
          as_token = ph.${secretName "as-token"};
          hs_token = ph.${secretName "hs-token"};
          username_template = "${name}_{{.}}";
        };
        matrix = {
          message_status_events = true;
          # Federation is off on this server.
          federate_rooms = false;
        };
        provisioning = {
          shared_secret = ph.${secretName "provisioning-secret"};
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
          pickle_key = ph.${secretName "pickle-key"};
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
        id = name;
        inherit url;
        as_token = ph.${secretName "as-token"};
        hs_token = ph.${secretName "hs-token"};
        sender_localpart = "${name}-sender";
        rate_limited = false;
        "de.sorunome.msc2409.push_ephemeral" = true;
        receive_ephemeral = true;
        namespaces = {
          users = [
            {
              regex = "^@${bot}:${lib.escapeRegex server}$";
              exclusive = true;
            }
            {
              regex = "^@${name}_.*:${lib.escapeRegex server}$";
              exclusive = true;
            }
          ];
          rooms = [ ];
          aliases = [ ];
        };
      };
    in
    {
      sops.secrets = {
        ${secretName "as-token"} = secret;
        ${secretName "hs-token"} = secret;
        ${secretName "pickle-key"} = secret;
        ${secretName "provisioning-secret"} = secret;
      }
      // extraSecrets { inherit secret unit; };
      # JSON is YAML; the bridge and Synapse read either.
      sops.templates = {
        ${configFile} = {
          owner = unit;
          group = unit;
          mode = "0400";
          restartUnits = [ "${unit}.service" ];
          content = render ph (builtins.toJSON settings);
        };
        ${registrationFile} = {
          owner = "matrix-synapse";
          group = "matrix-synapse";
          mode = "0400";
          restartUnits = [ "matrix-synapse.service" ];
          content = builtins.toJSON registration;
        };
      };

      services.matrix-synapse.settings.app_service_config_files = [
        config.sops.templates.${registrationFile}.path
      ];

      services.postgresql = {
        ensureDatabases = [ unit ];
        ensureUsers = [
          {
            name = unit;
            ensureDBOwnership = true;
          }
        ];
      };

      mountainous.features.matrix.bridges.${name}.provisioning = url;

      users.users.${unit} = {
        isSystemUser = true;
        group = unit;
        description = "${unit} bridge";
      };
      users.groups.${unit} = { };

      systemd.services.${unit} = {
        description = "${unit}, the Matrix-${title} bridge";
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
        path = path pkgs;
        serviceConfig = {
          User = unit;
          Group = unit;
          RuntimeDirectory = unit;
          WorkingDirectory = "/run/${unit}";
          ExecStart = "${lib.getExe package} -c ${
            config.sops.templates.${configFile}.path
          } -r /run/${unit}/registration.yaml -n";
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
        }
        // serviceConfig { inherit config pkgs; };
      };
    };
}
