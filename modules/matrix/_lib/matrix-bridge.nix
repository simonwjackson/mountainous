# One mautrix bridge as an appservice of the host's Synapse
# (modules/matrix/matrix.nix). Each bridge layer (modules/matrix-<name>.nix) calls
# this with its spec and gets its NixOS module and the evaluated wiring
# problems for its check; only what differs per network lives in the layer.
#
#   bridge = import ./matrix-bridge.nix { inherit self; } { name = "gvoice"; ... };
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
# (modules/matrix/matrix-router.nix), or through the bot's chat (`login`).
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
#
# Two config layouts:
#   bridgev2  mautrix-go's bridgev2 bridges (gvoice, telegram, signal...).
#             The spec's network section is the config's `network`; Sennit
#             signs in through the provisioning API (/v3, Matrix tokens).
#   legacy    the older mautrix-go bridges that never moved to bridgev2
#             (mautrix-discord). There is no network section: the spec's
#             `network` keys merge into the config's `bridge` section. The
#             provisioning API (/v1) takes only its shared secret, so the
#             router does not publish it and the well-known does not list
#             it: Sennit finds the bot (@<name>bot) and signs in through its
#             chat. The bridge builds its pickle key in, so there is no
#             matrix-<name>-pickle-key.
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
  # The config's `network` section (legacy: more of its `bridge` section):
  # { config, ph } -> attrs.
  network,
  # "bridgev2" or "legacy", as above.
  layout ? "bridgev2",
  # Whether he can leave a real group from Matrix. Whomever then asks the bridge
  # (com.beeper.send_state), and the bridge takes him out of the room only after
  # the network has let him go. A plain leave of the room, from any client,
  # leaves the group too. Switch it on only for a bridge whose source, at the
  # version pinned here, was read for it:
  #   signal, whatsapp, instagram  leave the group and keep the portal
  #   telegram, linkedin           then delete the portal and empty the room
  #   teams                        says that it left, and does nothing
  #   gvoice                       cannot
  leavesGroups ? false,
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
assert builtins.elem layout [
  "bridgev2"
  "legacy"
];
# The older bridges have no such switch.
assert leavesGroups -> layout == "bridgev2";
let
  legacy = layout == "legacy";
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
  # Where each wired value sits in a rendered config of this layout.
  view =
    settings:
    if legacy then
      {
        inherit (settings) appservice;
        inherit (settings.bridge) permissions provisioning encryption;
        databaseUri = settings.appservice.database.uri;
        doublePuppetSecrets = settings.bridge.login_shared_secret_map;
      }
    else
      {
        inherit (settings) appservice provisioning encryption;
        inherit (settings.bridge) permissions;
        databaseUri = settings.database.uri;
        doublePuppetSecrets = settings.double_puppet.secrets;
      };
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
      settings = view (parse ph tpl.${configFile}.content);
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
        settings.permissions == { ${admin} = "admin"; }
      ) "someone besides ${admin} may use the bridge"
      ++ want (
        settings.provisioning.shared_secret == token "provisioning-secret"
      ) "the provisioning secret is not from sops"
      ++ want (settings.encryption.allow && settings.encryption.default) "new portals are not encrypted"
      ++ want (
        settings.doublePuppetSecrets.${synapse.server_name} or "" == matrix.doublePuppetSecret
      ) "no double puppeting"
      ++ want (lib.hasPrefix "postgres:///${unit}?host=/run/postgresql" settings.databaseUri) "the bridge does not use the local PostgreSQL"
      ++ want (lib.elem unit c.services.postgresql.ensureDatabases) "PostgreSQL does not make the ${unit} database"
      ++ want (matrix.bridges ? ${name}) "the bridge has no entry in mountainous.features.matrix.bridges"
      ++ (
        if legacy then
          # Sennit speaks only provisioning /v3: a listed legacy bridge would
          # send it to an API the bridge does not have, past the bot chat
          # that works.
          want (
            (matrix.bridges.${name}.provisioning or "") == null
          ) "the router publishes the legacy provisioning API of ${name}, which takes only its shared secret"
          ++
            want (!(wellKnown ? ${name}))
              "the client well-known lists the legacy bridge ${name}; Sennit would skip its bot chat for a /v3 API it does not have"
        else
          want settings.provisioning.allow_matrix_auth "the provisioning API refuses Matrix tokens (Sennit)"
          ++ want (settings.encryption.pickle_key == token "pickle-key") "the pickle key is not from sops"
          ++ want (
            (matrix.bridges.${name}.provisioning or "") == url
          ) "the router does not send /_sennit/bridges/${name} to the bridge"
          ++ want (
            (wellKnown.${name} or "")
            == "https://${matrix.tailnetName}.hummingbird-lake.ts.net/_sennit/bridges/${name}"
          ) "the client well-known does not list ${name} for Sennit"
      )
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
      hostSecrets = ../../../secrets/hosts/${config.networking.hostName}.yaml;
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.${unit};
      secret = {
        sopsFile = hostSecrets;
        mode = "0400";
      };

      # What both layouts share.
      homeserver = {
        address = "http://127.0.0.1:${toString matrix.port}";
        domain = server;
        software = "standard";
      };
      appservice = {
        address = url;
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
      };
      database = {
        type = "postgres";
        uri = "postgres:///${unit}?host=/run/postgresql&sslmode=disable";
        max_open_conns = 5;
        max_idle_conns = 1;
      };
      permissions.${"@${matrix.admin}:${server}"} = "admin";
      provisioning = {
        shared_secret = ph.${secretName "provisioning-secret"};
        debug_endpoints = false;
      };
      # Sennit encrypts; new portals start encrypted, and a client that
      # does not can still talk to the bridge (require = false).
      encryption = {
        allow = true;
        default = true;
        require = false;
        appservice = false;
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

      # Partial config: the bridge fills every other key from its built-in
      # example at start, in memory (-n: it never writes the file back).
      settings = if legacy then legacySettings else bridgev2Settings;

      bridgev2Settings = {
        network = network { inherit config ph; };
        bridge = {
          command_prefix = commandPrefix;
          inherit permissions;
          relay.enabled = false;
          bridge_matrix_leave = leavesGroups;
          # A change of a group (its name, photo or members) shows in Matrix
          # only after the network took it, when the client asks this way.
          # Nothing changes for a client that does not ask.
          enable_send_state_requests = true;
        };
        inherit database homeserver logging;
        appservice = appservice // {
          public_address = "https://${matrix.tailnetName}.hummingbird-lake.ts.net";
          username_template = "${name}_{{.}}";
        };
        matrix = {
          message_status_events = true;
          # Federation is off on this server.
          federate_rooms = false;
        };
        provisioning = provisioning // {
          allow_matrix_auth = true;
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
        encryption = encryption // {
          pickle_key = ph.${secretName "pickle-key"};
        };
      };

      # The pre-bridgev2 layout: the database under appservice, all the rest
      # (and the spec's network keys) under bridge. Its pickle key is built in.
      legacySettings = {
        inherit homeserver logging;
        appservice = appservice // {
          inherit database;
        };
        bridge =
          lib.recursiveUpdate
            {
              username_template = "${name}_{{.}}";
              command_prefix = commandPrefix;
              inherit permissions encryption;
              message_status_events = true;
              # Federation is off on this server.
              federate_rooms = false;
              double_puppet_server_map = { };
              double_puppet_allow_discovery = false;
              login_shared_secret_map.${server} = matrix.doublePuppetSecret;
              provisioning = provisioning // {
                prefix = "/_matrix/provision";
              };
            }
            (network {
              inherit config ph;
            });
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
        ${secretName "provisioning-secret"} = secret;
      }
      // lib.optionalAttrs (!legacy) {
        ${secretName "pickle-key"} = secret;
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

      # A legacy bridge has no route and no well-known entry (see above).
      mountainous.features.matrix.bridges.${name} = {
        provisioning = if legacy then null else url;
        inherit title;
        listener = url;
      };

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
