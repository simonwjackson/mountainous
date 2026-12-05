# A household's personal assistants: one Pi assistant per person, each as its
# own Unix user with its own conversations, memory, and files, a shared
# Household assistant, and one tailnet name in front of them all:
# https://assistant.<tailnet>.
#
# The operating system keeps the people apart, not a prompt. Every instance
# runs as its own user and its state directory is 0700, so one person's
# assistant cannot read the other's conversations, memory, or files. The
# Household instance never reads a personal one either. The only shared path
# is the notebook directory, 3770 for the `household` group, which every
# instance writes and only a person's own confirmation fills. The sticky bit
# keeps each instance's file its own: no one can delete or rename another's.
#
# Host-owned units and storage; the application is deployed separately, like
# CLIProxyAPI. scripts/pi-assistant-deploy builds the core, the web app, and
# the tailnet node from their own repositories, copies the closure here, and
# points ${profile} at it. Units do not start until that profile exists.
{ self, ... }:
let
  profile = "/nix/var/nix/profiles/per-user/pi-assistant/application";
  stateOf = name: "/var/lib/pi-assistant-${name}";
  notebookDir = "/var/lib/pi-household-notebook";
  tsgoState = "/var/lib/assistant-tsgo";
  # Atlas, the planning module (assistant core ADR 0017/0018): one shared
  # service for every person, so a shared project is one record for both.
  atlasState = "/var/lib/atlas";
in
{
  # Each instance must stay its own user, private, persisted, and on loopback.
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            cfg = c.mountainous.features.pi-assistant or null;
            names = lib.attrNames cfg.people ++ [ "household" ];
            persisted = lib.listToAttrs (
              map (entry: lib.nameValuePair entry.directory entry) (
                lib.filter (
                  entry: !builtins.isString entry
                ) c.environment.persistence."/tundra/permafrost".directories
              )
            );
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
            unit = name: c.systemd.services."pi-assistant-${name}";
            gateway = c.mountainous.features.ai-gateway.enable or false;
          in
          lib.optionals (cfg != null && cfg.people != { }) (
            lib.concatMap (
              name:
              let
                service = unit name;
                dir = persisted.${stateOf name} or null;
              in
              want (
                service.enable == cfg.instances.enable
              ) "pi-assistant-${name} runtime does not follow instances.enable"
              ++ want (
                (c.systemd.units."pi-assistant-${name}.service".enable or false) == cfg.instances.enable
              ) "pi-assistant-${name} rendered unit does not follow instances.enable"
              ++ want (
                service.serviceConfig.User == "pi-${name}"
              ) "pi-assistant-${name} does not run as pi-${name}"
              ++ want (
                dir != null && dir.user == "pi-${name}" && dir.mode == "0700"
              ) "${stateOf name} is not persisted 0700 for pi-${name}"
              ++ want (!(service.environment ? ASSISTANT_HOST)) "pi-assistant-${name} sets ASSISTANT_HOST"
              ++ want (lib.elem "household" service.serviceConfig.SupplementaryGroups) "pi-${name} cannot write the notebook"
              ++ want (lib.any (lib.hasPrefix "d ${service.serviceConfig.WorkingDirectory} ") c.systemd.tmpfiles.rules) "pi-assistant-${name}'s working directory is not created before it starts"
              # An app runs as its person, on loopback only, with data in the person's state.
              ++ want (
                (cfg.people.${name}.apps or { }) == { }
                || lib.elem "d ${stateOf name}/apps 0700 pi-${name} pi-${name} -" c.systemd.tmpfiles.rules
              ) "${stateOf name}/apps is not created for pi-${name} before its apps start"
              ++ lib.concatMap (
                app:
                let
                  appUnit = c.systemd.services."assistant-app-${name}-${app}";
                in
                want (
                  appUnit.enable == cfg.people.${name}.apps.${app}.enable
                ) "assistant-app-${name}-${app} does not follow its app's enable"
                ++ want (
                  lib.elem "multi-user.target" appUnit.wantedBy == cfg.people.${name}.apps.${app}.enable
                ) "assistant-app-${name}-${app} starts at boot while its app is off, or not while on"
                ++ want (
                  appUnit.serviceConfig.User == "pi-${name}"
                ) "assistant-app-${name}-${app} does not run as pi-${name}"
                ++ want (
                  appUnit.environment.HOST == "127.0.0.1"
                ) "assistant-app-${name}-${app} is not loopback only"
                ++ want (lib.hasPrefix "${stateOf name}/apps/" appUnit.environment.STATE_DIRECTORY) "assistant-app-${name}-${app} keeps data outside ${name}'s state"
              ) (lib.attrNames (cfg.people.${name}.apps or { }))
              ++ lib.optionals gateway (
                want (
                  lib.elem "ai-gateway.service" service.wants
                  && lib.elem "ai-gateway.service" service.after
                  && lib.elem "cliproxyapi.service" service.after
                ) "pi-assistant-${name} must start after the front door and login keeper"
                ++ want (lib.elem "cliproxyapi-key:${c.sops.secrets.ai-gateway-key-assistant-rakku.path}" service.serviceConfig.LoadCredential) "pi-assistant-${name} does not load its front-door key"
                ++ want (
                  lib.elem "decide-api-key:${c.sops.secrets.ai-gateway-key-assistant-rakku.path}" service.serviceConfig.LoadCredential
                  && (service.environment.ASSISTANT_DECIDE_URL or null) == "http://127.0.0.1:8430/v1"
                ) "pi-assistant-${name} does not ask Jev through the front door"
              )
            ) names
            ++ want (
              (persisted.${notebookDir} or { mode = ""; }).mode == "3770"
              && persisted.${notebookDir}.group == "household"
            ) "the notebook directory is not 3770 for the household group"
            ++ want (
              lib.length (lib.unique (map (name: (unit name).serviceConfig.User) names)) == lib.length names
            ) "two instances share a user"
            ++ want (persisted ? ${tsgoState}) "the tailnet node's identity is not persisted"
            ++ want (
              c.systemd.services.assistant-tsgo.enable == cfg.instances.enable
            ) "assistant-tsgo does not follow instances.enable"
            ++ lib.optionals (!cfg.instances.enable) (
              want (lib.all
                (
                  secret:
                  !(lib.any (unit: lib.elem unit (secret.restartUnits or [ ])) (
                    map (name: "pi-assistant-${name}.service") names ++ [ "assistant-tsgo.service" ]
                  ))
                )
                (lib.attrValues c.sops.secrets ++ lib.attrValues c.sops.templates)
              ) "secret rotation names a paused Pi runtime"
            )
            ++ lib.optionals gateway (
              want (cfg.cliproxyapiPort == 8430) "assistant port does not point at the production front door"
              ++ want (
                cfg.cliproxyapiKeyFile == c.sops.secrets.ai-gateway-key-assistant-rakku.path
              ) "assistant does not use its dedicated gateway grant"
              ++ want (lib.all
                (
                  model: lib.elem model (builtins.head c.mountainous.features.ai-gateway.settings.gateway_keys).models
                )
                (
                  [ cfg.searchModel ]
                  ++ map (lib.removePrefix "cliproxyapi/") (
                    lib.attrValues cfg.lanes ++ lib.concatLists (lib.attrValues cfg.laneFallbacks)
                  )
                )
              ) "assistant lanes or web search request a model outside the gateway grant"
              ++ want (
                let
                  grant = builtins.head c.mountainous.features.ai-gateway.settings.gateway_keys;
                in
                lib.elem "jev" grant.models && lib.elem "systemone" grant.dialects
              ) "the assistant grant does not allow Jev (model jev, dialect systemone)"
              ++
                want (c.mountainous.features.ai-gateway.settings.providers.typesafe.prepaid or false)
                  "Jev must be prepaid: only the provider balance, never the gateway monthly cap, limits assistant decisions"
              ++ want (
                lib.all (
                  name:
                  (lib.elem "pi-assistant-${name}.service" c.sops.secrets.ai-gateway-key-assistant-rakku.restartUnits)
                  == cfg.instances.enable
                ) names
                && lib.elem "ai-gateway.service" c.sops.secrets.ai-gateway-key-assistant-rakku.restartUnits
              ) "assistant key rotation must restart the gateway and only enabled clients"
            )
          )
        ) self.nixosConfigurations
      );
    in
    {
      packages.claw-google-auth =
        pkgs.runCommand "claw-google-auth"
          {
            nativeBuildInputs = [ pkgs.makeWrapper ];
          }
          ''
            mkdir -p $out/bin $out/lib/claw-google-auth
            cp ${../scripts/claw-google-auth/start} $out/lib/claw-google-auth/start
            cp ${../scripts/claw-google-auth/wizard} $out/lib/claw-google-auth/wizard
            cp ${../scripts/claw-google-auth/oauth} $out/lib/claw-google-auth/oauth
            makeWrapper ${pkgs.python3}/bin/python3 $out/bin/claw-google-auth \
              --add-flags $out/lib/claw-google-auth/start \
              --prefix PATH : ${
                lib.makeBinPath [
                  pkgs.bash
                  pkgs.coreutils
                  pkgs.gnugrep
                  pkgs.ncurses
                  pkgs.systemd
                  pkgs.util-linux
                  pkgs.python3
                ]
              }
          '';
      checks.claw-google-auth =
        pkgs.runCommand "claw-google-auth-tests"
          {
            nativeBuildInputs = [
              pkgs.python3
              pkgs.bash
              pkgs.shellcheck
            ];
          }
          ''
            export PYTHONDONTWRITEBYTECODE=1
            bash -n ${../scripts/claw-google-auth/wizard}
            shellcheck -e SC2034 ${../scripts/claw-google-auth/wizard}
            python3 ${../tests/claw-google-auth.py} ${../scripts/claw-google-auth/start} ${
              self.packages.${pkgs.stdenv.hostPlatform.system}.gogcli
            }/bin/gog ${../scripts/claw-google-auth/oauth}
            touch $out
          '';
      checks.pi-assistant-skills =
        pkgs.runCommand "pi-assistant-skills"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.shellcheck
            ];
          }
          ''
            mkdir -p modules scripts
            cp ${./pi-assistant-skills.sh} modules/pi-assistant-skills.sh
            cp ${../scripts/test-pi-assistant-skills} scripts/test-pi-assistant-skills
            bash scripts/test-pi-assistant-skills
            touch "$out"
          '';
      checks.pi-assistant-remote-apps = import ../tests/pi-assistant-remote-apps.nix {
        flake = self;
        inherit pkgs;
      };
      checks.pi-assistant-deploy =
        pkgs.runCommand "pi-assistant-deploy-paused" { nativeBuildInputs = [ pkgs.python3 ]; }
          ''
            python3 ${../tests/pi-assistant-deploy.py} ${../scripts/pi-assistant-deploy}
            touch $out
          '';
      checks.pi-assistant-resources =
        if import ../tests/pi-assistant-resources.nix { flake = self; } then
          pkgs.runCommand "pi-assistant-resources" { } "touch $out"
        else
          throw "pi-assistant: instance resource contract failed";
      checks.pi-assistant =
        assert import ../tests/pi-assistant-atlas.nix {
          flake = self;
          inherit lib;
        };
        assert import ../tests/pi-assistant-runtime.nix {
          flake = self;
          inherit lib;
        };
        if problems == [ ] then
          pkgs.runCommand "pi-assistant" { } "touch $out"
        else
          throw "pi-assistant:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.pi-assistant =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.pi-assistant;
      # With the front door, core asks Jev (reflexes, thread choice, recall;
      # assistant ADR 0001) through it, on the same grant as the chat lanes.
      frontDoor = config.mountainous.features.ai-gateway.enable or false;
      people = lib.attrNames cfg.people;
      # Every instance gets the feature's shared skills; its own entry of the
      # same name wins.
      withShared = instance: instance // { skills = cfg.sharedSkills // (instance.skills or { }); };
      instances = lib.mapAttrs (name: ports: withShared (ports // { person = name; })) cfg.people // {
        household = withShared (
          cfg.household
          // {
            person = null;
          }
        );
      };

      # The model settings a new home starts from: the instance copies these
      # once, then they are its own.
      settingsSeed = pkgs.writeText "pi-assistant-settings.json" (
        builtins.toJSON {
          defaultProvider = "cliproxyapi";
          defaultModel = lib.removePrefix "cliproxyapi/" cfg.lanes.chat;
          defaultThinkingLevel = cfg.thinkingLevel;
          # A fallback that is not enabled resolves to no model, and the
          # instance refuses to start. Enable every lane model and fallback.
          enabledModels = lib.unique (
            lib.attrValues cfg.lanes ++ lib.concatLists (lib.attrValues cfg.laneFallbacks)
          );
        }
      );
      lanesSeed = pkgs.writeText "pi-assistant-model-lanes.json" (
        builtins.toJSON {
          version = 3;
          inherit (cfg) lanes;
          fallbacks = cfg.laneFallbacks;
        }
      );

      # Search: CLIProxyAPI's OpenAI search first, then Brave, then keyless.
      # Keys stay in the unit's credentials; pi-web-access runs the command.
      webSearch =
        name:
        pkgs.writeText "pi-assistant-web-search-${name}.json" (
          builtins.toJSON {
            toolActivation = "eager";
            workflow = "none";
            autoOpenBrowser = false;
            openaiResponsesUrl = "http://127.0.0.1:${toString cfg.cliproxyapiPort}/v1/responses";
            openaiApiKey = "!cat /run/credentials/pi-assistant-${name}.service/cliproxyapi-key";
            openaiSearchModel = cfg.searchModel;
            braveApiKey = "!cat /run/credentials/pi-assistant-${name}.service/brave-api-key";
            searchRouting = {
              providers = [
                "openai"
                "brave"
                "exa"
                "duckduckgo"
              ];
              useCurrentModel = false;
              fallbackOn = [
                "unsupported"
                "transient"
                "quota"
                "network"
                "invalid-response"
              ];
            };
          }
        );

      # External apps and built-in launcher overrides: the one file core reads.
      mcpServersOf =
        name:
        lib.mapAttrsToList (app: spec: {
          id = lib.replaceStrings [ "-" ] [ "_" ] app;
          inherit (spec) title readOnlyTools;
          url = "http://127.0.0.1:${toString spec.port}/mcp";
        }) (enabledAppsOf name)
        # Remote modules supply their own manifests, like Atlas. They have no
        # local units or startup port waits; core handles an unreachable module.
        ++ lib.mapAttrsToList (id: spec: {
          inherit id;
          inherit (spec) title url;
        }) instances.${name}.remoteApps
        # Atlas is a module: its manifest supplies tools, risks, capabilities
        # and the default view, so the entry names only where it is. The
        # Household instance has no person, and modules need one.
        ++ lib.optional (cfg.atlas != null && cfg.atlas.enable && instances.${name}.person != null) {
          id = "atlas";
          title = "Atlas";
          url = "http://127.0.0.1:${toString cfg.atlas.port}/mcp";
        }
        ++ lib.mapAttrsToList (id: defaultView: { inherit id defaultView; }) (
          instances.${name}.defaultViews or { }
        );
      mcpAppsOf =
        name:
        pkgs.writeText "pi-assistant-mcp-apps-${name}.json" (
          builtins.toJSON { servers = mcpServersOf name; }
        );
      appsOf = name: instances.${name}.apps or { };
      # An app that is off keeps its options, state and secrets; it only has
      # no running unit, no place in mcp-apps.json and no startup wait.
      enabledAppsOf = name: lib.filterAttrs (_: spec: spec.enable) (appsOf name);

      # Runs as the instance's user before each start. It keeps the host's
      # proxy address and key current in the home, and seeds a new home.
      prepare =
        name:
        pkgs.writeShellApplication {
          name = "pi-assistant-${name}-prepare";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.curl
            pkgs.jq
          ];
          text = ''
            umask 077
            state=${stateOf name}
            mkdir -p "$state/seed" "$state/agent" "$state/workspace"
            key=$(cat "$CREDENTIALS_DIRECTORY/cliproxyapi-key")
            jq -n --arg key "$key" '{baseUrl: "http://127.0.0.1:${toString cfg.cliproxyapiPort}", apiKey: $key}' \
              > "$state/seed/cliproxyapi.json"
            cp --no-preserve=mode ${settingsSeed} "$state/seed/settings.json"
            if [ -f "$state/agent/cliproxyapi.json" ]; then
              jq --arg key "$key" '.baseUrl = "http://127.0.0.1:${toString cfg.cliproxyapiPort}" | .apiKey = $key' \
                "$state/agent/cliproxyapi.json" > "$state/agent/cliproxyapi.json.new"
              mv "$state/agent/cliproxyapi.json.new" "$state/agent/cliproxyapi.json"
            fi
            # A home made before thinkingLevel existed gets it once; a level
            # the person set later stays theirs.
            if [ -f "$state/agent/settings.json" ]; then
              jq --arg level ${lib.escapeShellArg cfg.thinkingLevel} '.defaultThinkingLevel //= $level' \
                "$state/agent/settings.json" > "$state/agent/settings.json.new"
              mv "$state/agent/settings.json.new" "$state/agent/settings.json"
            fi
            cp --no-preserve=mode ${webSearch name} "$state/agent/web-search.json"
            ${
              if mcpServersOf name == [ ] then
                ''rm -f "$state/mcp-apps.json"''
              else
                ''cp --no-preserve=mode ${mcpAppsOf name} "$state/mcp-apps.json"''
            }
            # The core connects to its apps once, at start, and an app it cannot
            # reach has no tools until the next restart. An app's unit is
            # "started" before it listens, so wait for each app's port (60 s at
            # most; a dead app must not keep the assistant down).
            ${lib.concatMapStrings (spec: ''
              for _ in $(seq 60); do
                curl -s -o /dev/null -m 1 http://127.0.0.1:${toString spec.port}/ && break
                sleep 1
              done
            '') (lib.attrValues (enabledAppsOf name))}
            ${lib.optionalString (cfg.groceries != null) ''
              # The core wants an owner-only 0600 file. The credential is root's,
              # with an ACL for this user, so it is copied.
              mkdir -p "$state/.config/assistant"
              install -m 600 "$CREDENTIALS_DIRECTORY/groceries-service-token" \
                "$state/.config/assistant/groceries-service-token"
            ''}
            if [ ! -f "$state/model-lanes.json" ]; then
              cp --no-preserve=mode ${lanesSeed} "$state/model-lanes.json"
            fi
            # Managed extensions are store links. Drop the ones no longer
            # listed; never touch a local, non-store extension.
            mkdir -p "$state/agent/extensions"
            for link in "$state/agent/extensions"/*; do
              if [ -L "$link" ] && [[ $(readlink "$link") == /nix/store/* ]]; then
                case "''${link##*/}" in
                  ${
                    lib.concatStringsSep "|" ([ "''" ] ++ lib.attrNames (instances.${name}.extensions or { }))
                  }) ;;
                  *) rm -f "$link" ;;
                esac
              fi
            done
            ${lib.concatStrings (
              lib.mapAttrsToList (extension: source: ''
                ln -sfnT ${source} "$state/agent/extensions/${extension}"
              '') (instances.${name}.extensions or { })
            )}
            ${pkgs.bash}/bin/bash ${./pi-assistant-skills.sh} "$state/agent" ${
              lib.escapeShellArgs (
                lib.concatLists (
                  lib.mapAttrsToList (skill: source: [
                    skill
                    source
                  ]) (instances.${name}.skills or { })
                )
              )
            }
          '';
        };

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

      portsOption = voice: web: {
        voicePort = lib.mkOption {
          type = lib.types.port;
          default = voice;
        };
        webPort = lib.mkOption {
          type = lib.types.port;
          default = web;
        };
      };

      # Personal and Household instances use the same reviewed resources.
      resourceOptions = {
        remoteApps = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                title = lib.mkOption {
                  type = lib.types.str;
                  description = "The module's name in the assistant.";
                };
                url = lib.mkOption {
                  type = lib.types.strMatching "https?://[^[:space:]]+";
                  description = "The module's HTTP(S) MCP endpoint.";
                };
              };
            }
          );
          default = { };
          description = "Remote modules for this instance, by MCP server id. Only id, title and url are written to mcp-apps.json; the module manifest supplies its tools and risks. No local service is started and no remote port is waited on.";
        };
        skills = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          example = {
            scryer = "/nix/var/nix/profiles/per-user/pi-assistant/skills/scryer";
          };
          description = "Shared skill directories linked into this assistant's own agent directory. Sources must be absolute paths containing SKILL.md.";
        };
        extensions = lib.mkOption {
          type = lib.types.attrsOf lib.types.path;
          default = { };
          example = {
            ebay-seller = "/nix/store/...-pi-ebay-seller";
          };
          description = "Pi packages linked into this assistant's agent/extensions directory. Pi loads each one's package.json manifest. Their tools reach only this assistant.";
        };
        environmentFiles = lib.mkOption {
          type = lib.types.listOf lib.types.path;
          default = [ ];
          description = "systemd EnvironmentFile entries for this assistant only, for extensions that read their secrets from the environment. systemd reads them as root, so nothing is copied into the home.";
        };
        credentials = lib.mkOption {
          type = lib.types.attrsOf lib.types.path;
          default = { };
          example = {
            beszel-mcp-token = "/run/secrets/beszel-mcp-token";
          };
          description = "More secrets for this assistant, by name. Its tools read each one as $CREDENTIALS_DIRECTORY/<name>.";
        };
      };

      # Whether an instance acts on GitHub as the operator (modules/github.nix).
      githubOf = instance: instance.github or false;
    in
    {
      options.mountainous.features.pi-assistant = {
        instances.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Run the personal/Household Pi instances and assistant-tsgo. Disabling pauses only these runtimes and their dependent alert responder; apps, users, credentials, persistent state and application profiles stay available.";
        };
        sharedPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.agent-browser pkgs.chromium ]";
          description = "Commands on every assistant's PATH: each person's and the Household's. Use it for the programs a shared skill runs.";
        };
        sharedSkills = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          example = {
            agents = "/nix/var/nix/profiles/per-user/pi-assistant/skills/agents";
          };
          description = "Skills linked into every assistant: each person's and the Household's. A source is an absolute path to one skill (it holds SKILL.md) or to a collection of skills (its subdirectories hold SKILL.md); Pi reads a collection recursively. An instance's own skills entry of the same name wins.";
        };
        people = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options =
                portsOption 4317 4318
                // resourceOptions
                // {
                  github = lib.mkOption {
                    type = lib.types.bool;
                    default = false;
                    description = "Give this person's assistant the fleet's GitHub token, so its gh and git act as the operator.";
                  };
                  logbook = lib.mkOption {
                    type = lib.types.bool;
                    default = false;
                    description = "Give this person's assistant the training tools, which read and write this host's Logbook on loopback.";
                  };
                  defaultViews = lib.mkOption {
                    type = lib.types.attrsOf (
                      lib.types.submodule {
                        options = {
                          tool = lib.mkOption { type = lib.types.str; };
                          input = lib.mkOption { type = lib.types.attrsOf (pkgs.formats.json { }).type; };
                        };
                      }
                    );
                    default = { };
                    description = "Temporary default launcher views for built-in MCP servers, by server id. Core validates the tool is read-only and accepts the input. Only input strings exactly matching $today or $today+/-Nd (N 0–366) expand to dates at open time, using the person's 03:00 day boundary.";
                  };
                  apps = lib.mkOption {
                    type = lib.types.attrsOf (
                      lib.types.submodule {
                        options = {
                          enable = lib.mkOption {
                            type = lib.types.bool;
                            default = true;
                            description = "Run this app. Off stops and removes only its unit and its mcp-apps.json entry; its options, port, state directory and secrets stay, so turning it on again restores it.";
                          };
                          title = lib.mkOption {
                            type = lib.types.str;
                            description = "The app's name in the assistant, such as \"To-do board\".";
                          };
                          port = lib.mkOption {
                            type = lib.types.port;
                            description = "The app's loopback port.";
                          };
                          environment = lib.mkOption {
                            type = lib.types.attrsOf lib.types.str;
                            default = { };
                            description = "Non-secret configuration for this app.";
                          };
                          credentials = lib.mkOption {
                            type = lib.types.attrsOf lib.types.path;
                            default = { };
                            description = "Secrets loaded as systemd credentials, never copied to the app store.";
                          };
                          readOnlyTools = lib.mkOption {
                            type = lib.types.listOf lib.types.str;
                            default = [ ];
                            description = "Tools that only read. Core counts every other call as a change.";
                          };
                        };
                      }
                    );
                    default = { };
                    example = {
                      todo-board = {
                        title = "To-do board";
                        port = 3170;
                        readOnlyTools = [
                          "list_todos"
                          "board_state"
                        ];
                      };
                    };
                    description = "This person's own apps (assistant/apps, core ADR 0006), by package name. Each runs as this person's user on loopback, keeps its data in the person's state, and shows in their assistant through mcp-apps.json.";
                  };
                };
            }
          );
          default = { };
          example = {
            simon = {
              voicePort = 4317;
              webPort = 4318;
            };
          };
          description = "Each person's own assistant, by name, with its loopback ports. Names sort alphabetically in the app's picker.";
        };
        household = portsOption 4337 4338 // resourceOptions;
        tailnet = lib.mkOption {
          type = lib.types.str;
          example = "example.ts.net";
        };
        tailnetName = lib.mkOption {
          type = lib.types.str;
          default = "assistant";
        };
        extraWebOrigins = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "https://vela.example.ts.net" ];
          description = "More exact browser origins for ASSISTANT_WEB_ORIGINS, beside the assistant's own: other apps that call the assistant, such as Vela.";
        };
        homePlace = lib.mkOption {
          type = lib.types.str;
          description = "ASSISTANT_HOME_PLACE: name|latitude|longitude|timezone.";
        };
        cliproxyapiPort = lib.mkOption {
          type = lib.types.port;
          default = 8317;
        };
        cliproxyapiKeyFile = lib.mkOption { type = lib.types.path; };
        braveApiKeyFile = lib.mkOption { type = lib.types.path; };
        searchModel = lib.mkOption {
          type = lib.types.str;
          default = "gpt-5.6-luna";
        };
        speechUrl = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "An OpenAI-compatible speech service for the voice link.";
        };
        atlas = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.submodule {
              options.enable = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Run Atlas and advertise it to personal instances. Disabling retains its user, group and persistent state mount for a later explicit restore.";
              };
              options.port = lib.mkOption {
                type = lib.types.port;
                default = 3180;
                description = "Atlas's loopback port.";
              };
            }
          );
          default = null;
          description = "Atlas, the shared planning module. One service serves every person; each personal instance lists it in mcp-apps.json.";
        };
        groceries = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.submodule {
              options = {
                url = lib.mkOption {
                  type = lib.types.str;
                  example = "https://groceries.example.ts.net";
                  description = "ASSISTANT_GROCERIES_BASE_URL: the groceries app's HTTPS origin.";
                };
                tokenFile = lib.mkOption {
                  type = lib.types.path;
                  description = "The shared service token. Every instance reads it as the groceries-service-token credential.";
                };
              };
            }
          );
          default = null;
          description = "The household groceries app, which the assistants call with a shared service token.";
        };
        lanes = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          description = "The model lanes a new home starts with.";
        };
        thinkingLevel = lib.mkOption {
          type = lib.types.enum [
            "off"
            "minimal"
            "low"
            "medium"
            "high"
            "xhigh"
          ];
          default = "medium";
          description = "The thinking level a new conversation starts with (Pi defaultThinkingLevel). Seeds a new home, and fills it into an existing home that has none.";
        };
        laneFallbacks = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf lib.types.str);
          description = "Fallback models per lane. The core refuses a lanes file that leaves a lane out.";
        };
        mcpServers = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf (pkgs.formats.json { }).type);
          readOnly = true;
          internal = true;
          description = "The MCP server entries written to each instance's mcp-apps.json.";
        };
        installedSkills = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
          readOnly = true;
          internal = true;
          description = "The skills each instance links, by instance: sharedSkills with its own skills over them.";
        };
      };

      config = lib.mkIf (cfg.people != { }) {
        mountainous.features.pi-assistant.mcpServers = lib.mapAttrs (name: _: mcpServersOf name) instances;
        mountainous.features.pi-assistant.installedSkills = lib.mapAttrs (
          _: instance: instance.skills
        ) instances;
        assertions = [
          {
            assertion = !(cfg.people ? household);
            message = "pi-assistant: \"household\" is the shared instance, not a person.";
          }
          {
            assertion =
              let
                ports = lib.concatMap (
                  instance:
                  [
                    instance.voicePort
                    instance.webPort
                  ]
                  ++ map (app: app.port) (lib.attrValues (instance.apps or { }))
                ) (lib.attrValues instances);
              in
              lib.length (lib.unique ports) == lib.length ports;
            message = "pi-assistant: two instances share a port.";
          }
          {
            assertion =
              let
                lanes = [
                  "background"
                  "chat"
                  "creative"
                  "mechanical"
                ];
              in
              lib.attrNames cfg.lanes == lanes && lib.attrNames cfg.laneFallbacks == lanes;
            message = "pi-assistant: lanes and laneFallbacks must each name chat, creative, mechanical, and background.";
          }
        ];

        # The deploy script sets this profile; units wait for it. Each unit's
        # WorkingDirectory is its workspace, which a new, empty home lacks:
        # systemd changes into it before ExecStartPre can create it.
        systemd.tmpfiles.rules = [
          "d /nix/var/nix/profiles/per-user/pi-assistant 0755 root root -"
        ]
        ++ lib.mapAttrsToList (
          name: _: "d ${stateOf name}/workspace 0700 pi-${name} pi-${name} -"
        ) instances
        # Each app's data directory, inside its person's persisted state.
        ++ lib.concatLists (
          lib.mapAttrsToList (
            name: _:
            # The parent first: tmpfiles refuses a root-owned step under the
            # person's own directory ("unsafe path transition").
            lib.optional (appsOf name != { }) "d ${stateOf name}/apps 0700 pi-${name} pi-${name} -"
            ++ lib.mapAttrsToList (app: _: "d ${stateOf name}/apps/${app} 0700 pi-${name} pi-${name} -") (
              appsOf name
            )
          ) instances
        );

        users.groups = {
          household = { };
          assistant-tsgo = { };
        }
        // lib.optionalAttrs (cfg.atlas != null) { pi-atlas = { }; }
        // lib.mapAttrs' (name: _: lib.nameValuePair "pi-${name}" { }) instances;
        users.users = {
          assistant-tsgo = {
            isSystemUser = true;
            group = "assistant-tsgo";
            home = tsgoState;
          };
        }
        // lib.optionalAttrs (cfg.atlas != null) {
          pi-atlas = {
            isSystemUser = true;
            group = "pi-atlas";
            home = atlasState;
            description = "Atlas, the shared planning module";
          };
        }
        // lib.mapAttrs' (
          name: _:
          lib.nameValuePair "pi-${name}" {
            isSystemUser = true;
            group = "pi-${name}";
            extraGroups = [ "household" ];
            home = stateOf name;
            description = "Pi assistant for ${name}";
          }
        ) instances;

        # Root is tmpfs. Conversations, memory, and the tailnet identity live
        # on the persistent volume.
        environment.persistence."/tundra/permafrost".directories =
          lib.mapAttrsToList (name: _: {
            directory = stateOf name;
            user = "pi-${name}";
            group = "pi-${name}";
            mode = "0700";
          }) instances
          ++ [
            {
              directory = notebookDir;
              user = "root";
              group = "household";
              mode = "3770";
            }
            {
              directory = tsgoState;
              user = "assistant-tsgo";
              group = "assistant-tsgo";
              mode = "0700";
            }
          ]
          ++ lib.optional (cfg.atlas != null) {
            directory = atlasState;
            user = "pi-atlas";
            group = "pi-atlas";
            mode = "0700";
          };

        systemd.services =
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
          };
      };
    };
}
