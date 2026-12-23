{
  cfg,
  lib,
  pkgs,
  instances,
  enabledAppsOf,
}:
let
  inherit (import ./_assistant-paths.nix) stateOf;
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
in
{
  inherit mcpServersOf prepare;
}
