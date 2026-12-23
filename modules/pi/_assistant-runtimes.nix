{
  cfg,
  config,
  lib,
  pkgs,
  instances,
  appsOf,
  enabledAppsOf,
  prepare,
  self,
}:
let
  inherit (import ./_assistant-paths.nix)
    profile
    stateOf
    notebookDir
    tsgoState
    atlasState
    ;
  # With the front door, core asks Jev (reflexes, thread choice, recall;
  # assistant ADR 0001) through it, on the same grant as the chat lanes.
  frontDoor = config.mountainous.features.ai-gateway.enable or false;
  people = lib.attrNames cfg.people;
  environmentOf =
    name: instance:
    {
      ASSISTANT_HOME = stateOf name;
      HOME = stateOf name;
      PI_OPERATOR_AGENT_DIR = "${stateOf name}/seed";
      ASSISTANT_PORT = toString instance.voicePort;
      ASSISTANT_WEB_PORT = toString instance.webPort;
      ASSISTANT_WEB_ROOT = "${profile}/share/assistant-web";
      ASSISTANT_WEB_ORIGINS = lib.concatStringsSep "," (
        [ "https://${cfg.tailnetName}.${cfg.tailnet}" ] ++ cfg.extraWebOrigins
      );
      ASSISTANT_WEB_AUTH = "tailnet";
      ASSISTANT_HOME_PLACE = cfg.homePlace;
      ASSISTANT_PEOPLE = lib.concatStringsSep "," people;
      ASSISTANT_NOTEBOOK = "${notebookDir}/notebook.jsonl";
    }
    // lib.optionalAttrs (instance.person != null) { ASSISTANT_PERSON = instance.person; }
    // lib.optionalAttrs (instance.person != null) {
      # Household routing (core ADR 0011): a personal instance sends
      # household-bound requests to Household's own RPC, never through tsgo.
      ASSISTANT_HOUSEHOLD_RPC_URL = "http://127.0.0.1:${toString cfg.household.voicePort}/rpc";
    }
    // lib.optionalAttrs (instance.person == "simon") {
      # The fleet CLI owns ntfy authentication and the notification schema.
      NOTIFY_URL = config.mountainous.notifications.server;
      NOTIFY_TOKEN_FILE = "/run/credentials/pi-assistant-${name}.service/notify-token";
      NOTIFY_BUTTON_TOKEN_FILE = "/run/credentials/pi-assistant-${name}.service/notify-button-token";
      # Simon approved the persona's therapy skill on 2026-11-05 (core ADR 0014).
      ASSISTANT_THERAPY = "1";
    }
    // lib.optionalAttrs (instance.person == null) { ASSISTANT_HOUSEHOLD = "1"; }
    // lib.optionalAttrs (cfg.speechUrl != null) { ASSISTANT_SPEECH_URL = cfg.speechUrl; }
    // lib.optionalAttrs frontDoor {
      ASSISTANT_DECIDE_URL = "http://127.0.0.1:${toString cfg.cliproxyapiPort}/v1";
    }
    // lib.optionalAttrs (instance.logbook or false) {
      # Training tools and the training live-UI domain (assistant core). Core
      # also refuses them for anyone but Simon's personal instance.
      ASSISTANT_LOGBOOK_URL = "http://127.0.0.1:3160";
    }
    // lib.optionalAttrs (cfg.groceries != null) {
      ASSISTANT_GROCERIES_BASE_URL = cfg.groceries.url;
      # ExecStartPre copies the credential here (see prepare).
      ASSISTANT_GROCERIES_TOKEN_PATH = "${stateOf name}/.config/assistant/groceries-service-token";
    };

  # Whether an instance acts on GitHub as the operator (modules/fleet/access/github.nix).
  githubOf = instance: instance.github or false;
in
lib.mapAttrs' (
  name: instance:
  lib.nameValuePair "pi-assistant-${name}" {
    enable = cfg.instances.enable;
    description = "Pi assistant: ${name}";
    wantedBy = lib.optional cfg.instances.enable "multi-user.target";
    wants = [
      "network-online.target"
    ]
    ++ lib.optional (config.mountainous.features.ai-gateway.enable or false) "ai-gateway.service"
    ++ lib.mapAttrsToList (app: _: "assistant-app-${name}-${app}.service") (enabledAppsOf name);
    after = [
      "network-online.target"
      "cliproxyapi.service"
    ]
    ++ lib.optional (config.mountainous.features.ai-gateway.enable or false) "ai-gateway.service"
    ++ lib.mapAttrsToList (app: _: "assistant-app-${name}-${app}.service") (enabledAppsOf name);
    environment = environmentOf name instance;
    # The application brings its own tools; the host adds the signed-in
    # gh and the commands the shared skills run.
    path =
      cfg.sharedPackages
      ++ lib.optional (githubOf instance) config.mountainous.github.package
      ++ lib.optional (
        instance.person == "simon"
      ) self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
    unitConfig = {
      ConditionPathExists = "${profile}/bin/assistant";
      RequiresMountsFor = [
        (stateOf name)
        notebookDir
      ];
    };
    serviceConfig = {
      User = "pi-${name}";
      Group = "pi-${name}";
      SupplementaryGroups = [ "household" ];
      WorkingDirectory = "${stateOf name}/workspace";
      LoadCredential = [
        "cliproxyapi-key:${cfg.cliproxyapiKeyFile}"
        "brave-api-key:${cfg.braveApiKeyFile}"
      ]
      # Core reads $CREDENTIALS_DIRECTORY/decide-api-key for Jev.
      ++ lib.optional frontDoor "decide-api-key:${cfg.cliproxyapiKeyFile}"
      ++ lib.optional (githubOf instance) "github-token:${config.sops.secrets.github-token.path}"
      ++ lib.optional (cfg.groceries != null) "groceries-service-token:${cfg.groceries.tokenFile}"
      ++ lib.optionals (instance.person == "simon") [
        "notify-token:${config.sops.secrets.notify-agent-token.path}"
        "notify-button-token:${config.sops.secrets.notify-button-token.path}"
      ]
      ++ lib.mapAttrsToList (name: file: "${name}:${file}") (instance.credentials or { });
      # Scratch clones of repositories: on disk, never persisted,
      # safe to delete. $CACHE_DIRECTORY points here.
      EnvironmentFile = instance.environmentFiles or [ ];
      CacheDirectory = "pi-assistant-${name}";
      CacheDirectoryMode = "0700";
      ExecStartPre = "${prepare name}/bin/pi-assistant-${name}-prepare";
      ExecStart = "${profile}/bin/assistant serve";
      # The notebook is 0660 and the household group writes it.
      UMask = "0007";
      Restart = "on-failure";
      RestartSec = 3;
      TimeoutStopSec = 30;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [
        (stateOf name)
        notebookDir
      ];
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
    };
  }
) instances
# Each person's apps: the person's own user, loopback, data in their state.
// lib.concatMapAttrs (
  name: _:
  lib.mapAttrs' (
    app: spec:
    lib.nameValuePair "assistant-app-${name}-${app}" {
      inherit (spec) enable;
      description = "${spec.title} for ${name}'s assistant";
      wantedBy = lib.optional spec.enable "multi-user.target";
      wants = [
        "network-online.target"
      ]
      ++ lib.optional (frontDoor && app == "google") "ai-gateway.service";
      after = [
        "network-online.target"
      ]
      ++ lib.optional (frontDoor && app == "google") "ai-gateway.service";
      environment =
        lib.optionalAttrs (app == "google") {
          GOG_BIN = "${self.packages.${pkgs.stdenv.hostPlatform.system}.gogcli}/bin/gog";
          GOG_KEYRING_BACKEND = "file";
          ASSISTANT_DECIDE_URL = "http://127.0.0.1:${toString cfg.cliproxyapiPort}/v1";
          MECHANICAL_BASE_URL = "http://127.0.0.1:${toString cfg.cliproxyapiPort}/v1";
          MECHANICAL_MODEL = lib.removePrefix "cliproxyapi/" cfg.lanes.mechanical;
        }
        // {
          HOST = "127.0.0.1";
          PORT = toString spec.port;
          STATE_DIRECTORY = "${stateOf name}/apps/${app}";
          HOME = "${stateOf name}/apps/${app}";
          TZ = builtins.elemAt (lib.splitString "|" cfg.homePlace) 3;
        }
        // spec.environment;
      unitConfig = {
        ConditionPathExists = "${profile}/bin/${app}";
        RequiresMountsFor = [ (stateOf name) ];
      };
      preStart = lib.optionalString (app == "google" && spec.credentials ? gog-oauth-client) ''
        "$GOG_BIN" auth credentials set "$CREDENTIALS_DIRECTORY/gog-oauth-client" >/dev/null
      '';
      serviceConfig = {
        User = "pi-${name}";
        Group = "pi-${name}";
        ExecStart = "${profile}/bin/${app}";
        LoadCredential = lib.mapAttrsToList (credential: file: "${credential}:${file}") spec.credentials;
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = 3;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [ "${stateOf name}/apps/${app}" ];
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
        ];
      };
    }
  ) (appsOf name)
) instances
// lib.optionalAttrs (cfg.atlas != null) {
  # Its own user and state, loopback only. People are told apart by
  # the x-assistant-person label, a courtesy, not a security boundary.
  atlas = {
    enable = cfg.atlas.enable;
    description = "Atlas, the shared planning module";
    wantedBy = lib.optional cfg.atlas.enable "multi-user.target";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = {
      PORT = toString cfg.atlas.port;
      ATLAS_DB = "${atlasState}/atlas.sqlite";
      ATLAS_PEOPLE = lib.concatStringsSep "," (lib.attrNames cfg.people);
      ATLAS_TIMEZONE = builtins.elemAt (lib.splitString "|" cfg.homePlace) 3;
    };
    unitConfig = {
      ConditionPathExists = "${profile}/bin/atlas";
      RequiresMountsFor = [ atlasState ];
    };
    serviceConfig = {
      User = "pi-atlas";
      Group = "pi-atlas";
      ExecStart = "${profile}/bin/atlas";
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = 3;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ atlasState ];
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
      ];
    };
  };
}
// {
  assistant-tsgo = {
    enable = cfg.instances.enable;
    description = "Assistant tailnet node: https://${cfg.tailnetName}.${cfg.tailnet}";
    wantedBy = lib.optional cfg.instances.enable "multi-user.target";
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
    ]
    ++ lib.mapAttrsToList (name: _: "pi-assistant-${name}.service") instances;
    unitConfig = {
      ConditionPathExists = "${profile}/bin/assistant-tsgo";
      RequiresMountsFor = [ tsgoState ];
    };
    serviceConfig = {
      User = "assistant-tsgo";
      Group = "assistant-tsgo";
      ExecStart = lib.concatStringsSep " " (
        [
          "${profile}/bin/assistant-tsgo"
          "--name ${cfg.tailnetName}"
          "--expected-fqdn ${cfg.tailnetName}.${cfg.tailnet}"
          "--state ${tsgoState}"
          "--household http://127.0.0.1:${toString cfg.household.webPort}"
        ]
        ++ lib.mapAttrsToList (
          name: ports:
          "--person ${name}=http://127.0.0.1:${toString ports.webPort},http://127.0.0.1:${toString ports.voicePort}"
        ) cfg.people
      );
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = 3;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ tsgoState ];
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
    };
  };
}
