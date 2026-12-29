{
  inputs,
  lib,
  pkgs,
  person,
  package,
  profilePath,
}:
let
  # Local, not a front-door row: it works on files only this container holds.
  imageKit = import ./claw-image-kit.nix { inherit pkgs; };
  imageKitServer = {
    command = "${imageKit}/bin/claw-image-kit";
    args = [
      "--read-root"
      person.workspacePath
      "--read-root"
      "/var/lib/openclaw/media"
      "--out-dir"
      "/var/lib/openclaw/media/image-kit"
    ];
  };
  # Native catalog limits, approved by Simon and probed through openclaw@yari.
  # contextTokens is an active-input budget, not the model's native window.
  chatModelLimits = {
    "claude-opus-5-5" = {
      contextWindow = 1000000;
      maxTokens = 128000;
    };
    "gpt-6.1-sol" = {
      contextWindow = 500000;
      maxTokens = 128000;
      contextTokens = 272000;
    };
    "gemini-3.8-flash-high" = {
      contextWindow = 1048576;
      maxTokens = 65536;
    };
  };
  # The Scryer MCP App's tools (modules/media/identities/_packages/media-tsnet-proxy/scryer_app.go).
  scryerAppTools = [
    "scryer_search"
    "scryer_title"
    "scryer_add"
    "scryer_monitor"
  ];
  # Both gateways' shared tools, on rows that admit both nodes (modules/ai/gateway/_lib/ai-mcp-rows.nix).
  rows = import ../../ai/gateway/_lib/ai-mcp-rows.nix;
  sharedMcpServers = {
    claw-maps = {
      row = "maps";
      inherit (rows.maps) tools;
    };
    claw-websearch = {
      row = "websearch";
      inherit (rows.websearch) tools;
    };
  };
  origin = "https://${person.nodeName}.hummingbird-lake.ts.net";
  launch = pkgs.writeShellScript "openclaw-start" ''
    set -euo pipefail
    FRONT_DOOR_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/front-door")"
    OPENCLAW_GATEWAY_PASSWORD="$(cat "$CREDENTIALS_DIRECTORY/gateway-token")"
    export FRONT_DOOR_API_KEY OPENCLAW_GATEWAY_PASSWORD
    exec ${profilePath}/bin/openclaw gateway --port 18789
  '';
in
{
  enable = true;
  inherit package;
  execStart = "${launch}";
  restartSec = 10;
  environment = {
    HOME = "/var/lib/openclaw";
    OPENCLAW_NIX_MODE = "1";
    OPENCLAW_DISABLE_PERSISTED_PLUGIN_REGISTRY = "1";
  };
  config = {
    gateway = {
      mode = "local";
      bind = "loopback";
      port = 18789;
      publicOrigin = origin;
      # Per-person sign-in. claw-tailnet's own `tailscale serve` deletes any
      # client Tailscale-User-* headers and sets the WhoIs login (none for
      # tagged nodes). OpenClaw gets no tailscaled access (InaccessiblePaths).
      # Loopback trust means a process in this container could forge a
      # login; the gateway user is already the untrusted party, and its
      # agents have no shell tool. The password (OPENCLAW_GATEWAY_PASSWORD)
      # works only for local-direct clients: openclaw-admin and the brief.
      auth = {
        mode = "trusted-proxy";
        allowTailscale = false;
        trustedProxy = {
          userHeader = "tailscale-user-login";
          requiredHeaders = [
            "x-forwarded-proto"
            "x-forwarded-host"
          ];
          allowUsers = [ person.login ];
          allowLoopback = true;
        };
      };
      # One person; same-agent sub-agents need sessions.others=write.
      # operator.admin only where the person sets operatorAdmin.
      roles = {
        default = person.roleName;
        definitions.${person.roleName} = {
          sessions.others = "write";
          agents = [ person.agentId ];
          scopes = [
            "operator.read"
            "operator.write"
            "operator.approvals"
            "operator.questions"
          ]
          ++ lib.optional (person.operatorAdmin or false) "operator.admin";
        };
      };
      trustedProxies = [
        "127.0.0.1"
        "::1"
      ];
      controlUi.allowedOrigins = [ origin ];
    };
    agents = {
      # Two agents need explicit owners. These pin, for main, what the
      # retired `default = true` marker meant (as `openclaw doctor --fix`).
      ownership = "explicit";
      defaults = {
        thinkingDefault = "medium";
        subagents.maxChildrenPerAgent = 8;
        mediaModels.image = {
          primary = "openai/gemini-3.1-flash-image";
          fallbacks = [ "openai/gpt-image-2" ];
        };
        model.primary = "front-door/claude-opus-5-5";
        # The pdf tool registers only when a PDF model resolves. Automatic
        # resolution does not count front-door's key as usable auth, so name
        # it here; front-door is not native PDF, so pages are extracted.
        pdfModel.primary = "front-door/claude-opus-5-5";
        workspace = person.workspacePath;
        systemAgent.agentId = person.agentId;
        sessionStore.agentId = person.agentId;
      };
      entries = {
        ${person.agentId} = {
          identity = person.identity;
          workspace = person.workspacePath;
          agentDir = "/var/lib/openclaw/agents/${person.agentId}/agent";
          # Off for both (Simon, 2026-12-27). Without this line 2026.11.3 falls back to 30 minutes; "0m" also marks the job in the
          # stored data as disabled, and 2026.12 keeps it so when it makes an ordinary job of it. 2026.12 refuses this setting:
          # take it out in the same switch that brings that version.
          heartbeat.every = "0m";
        }
        // lib.optionalAttrs (person ? agentTools) { tools = person.agentTools; };
      }
      // (person.extraAgents or { });
    };
    talk = {
      inherit (person) agentId;
    }
    // lib.optionalAttrs (person.enableVoice or false) {
      realtime.mode = "stt-tts";
    };
    ${if person.enableVoice or false then "tts" else null} = {
      provider = "openai";
      providers.openai = {
        baseUrl = "https://ai.hummingbird-lake.ts.net/v1";
        apiKey = "\${FRONT_DOOR_API_KEY}";
        model = "kokoro";
        speakerVoice = "af_heart";
        responseFormat = "wav";
      };
    };
    models = {
      mode = "replace";
      providers.front-door = {
        baseUrl = "https://ai.hummingbird-lake.ts.net/v1";
        timeoutSeconds = 600;
        apiKey = "\${FRONT_DOOR_API_KEY}";
        api = "openai-completions";
        models =
          map
            (
              id:
              {
                inherit id;
                name = id;
                input = [
                  "text"
                  "image"
                ];
                reasoning = true;
              }
              // chatModelLimits.${id}
            )
            [
              "claude-opus-5-5"
              "gpt-6.1-sol"
              "gemini-3.8-flash-high"
            ];
      };
    };
    # Use the Images dialect, not Gemini's native API, at the same front door.
    models.providers.openai = {
      baseUrl = "https://ai.hummingbird-lake.ts.net/v1";
      timeoutSeconds = 600;
      apiKey = "\${FRONT_DOOR_API_KEY}";
      api = "openai-completions";
      # File transcription honors this provider-scoped private-network opt-in.
      ${if person.enableVoice or false then "request" else null} = {
        allowPrivateNetwork = true;
      };
      models =
        map
          (id: {
            inherit id;
            name = id;
          })
          [
            "gemini-3.1-flash-image"
            "gpt-image-2"
          ];
    };
    # The front-door grant has no embeddings dialect. Keep memory local/FTS.
    memory.search.provider = "none";
    mcp = {
      sessionIdleTtlMs = 600000;
      servers =
        lib.mapAttrs (
          name: endpoint:
          {
            transport = "streamable-http";
            # Every tool server is a row on the production front door
            # (modules/ai/gateway/_lib/ai-mcp-rows.nix). No per-tool node remains.
            url = "https://ai.hummingbird-lake.ts.net/mcp/${
              endpoint.row or (throw "${person.name}: MCP server ${name} names no row in modules/ai/gateway/_lib/ai-mcp-rows.nix")
            }";
            toolFilter.include = endpoint.tools;
          }
          // lib.optionalAttrs (endpoint ? codex) { inherit (endpoint) codex; }
        ) (sharedMcpServers // person.mcpServers)
        // {
          claw-image-kit = imageKitServer;
        }
        // lib.optionalAttrs (person.enableCanva or false) {
          canva = import ./openclaw-canva.nix;
        }
        // lib.listToAttrs (
          map (
            server:
            if server ? bundledDemoTool then
              let
                demo = import ./openclaw-demo.nix {
                  inherit pkgs inputs;
                  node = package.runtimeNode;
                  name = server.name;
                  tool = server.bundledDemoTool;
                };
              in
              {
                inherit (server) name;
                value = {
                  command = "${demo}/bin/mcp-server-${server.name}";
                  args = [ "--stdio" ];
                };
              }
            else
              server
          ) (person.extraMcpServers or [ ])
        );
      apps = {
        enabled = true;
        sandboxPort = 18790;
        sandboxOrigin = "${origin}:8443";
      };
    };
    skills.allowBundled = [
      "weather"
      "visualize"
      "diagram-maker"
    ];
    skills.entries.clawhub.enabled = false;
    # Shared by both agents: the hand-kept skills in modules/openclaw/_lib/openclaw-skills.
    skills.load.extraDirs = [
      # Without the skill of an app that is off.
      "${builtins.path {
        name = "shared";
        path = ./openclaw-skills/shared;
        filter = path: _: import ../../pace/_on.nix || baseNameOf path != "pace";
      }}"
      "${./openclaw-skills + "/${person.name}"}"
    ]
    ++ (person.extraSkillFolders or [ ]);
    # Only the plugins needed by the approved browser, memory, images and web tools.
    plugins = {
      enabled = true;
      allow = [
        "browser"
        "memory-core"
        "openai"
        "web-readability"
        "session-share"
        "document-extract"
      ]
      ++ (person.extraPlugins or [ ]);
      entries.session-share = {
        enabled = true;
        config.share.groups = [ "Shared" ];
      };
    };
    discovery.mdns.mode = "off";
    browser = {
      enabled = true;
      headless = true;
      defaultProfile = "openclaw";
      executablePath = "${pkgs.chromium}/bin/chromium";
      # 2026.11.3's Images adapter only honors this shared opt-in, not
      # allowedHostnames or providers.openai.request.allowPrivateNetwork.
      # Tailnet ACLs and the fail-closed container firewall remain the boundary.
      ssrfPolicy.dangerouslyAllowPrivateNetwork = true;
    };
    tools = {
      ${if person.enableVoice or false then "media" else null} = {
        audio.enabled = true;
        models = [
          {
            provider = "openai";
            model = "whisper-1";
            language = "en";
            capabilities = [ "audio" ];
          }
        ];
      };
      profile = "full";
      allow = [
        "ask_user"
        "group:memory"
        "group:fs"
        "group:web"
        "cron"
        "heartbeat_respond"
        "progress_card"
        "group:sessions"
        "agents_list"
        "browser"
        "view_image"
        "pdf"
        "image_generate"
        "bundle-mcp"
      ]
      ++ map (tool: "claw-image-kit__${tool}") imageKit.toolNames
      ++ lib.concatMap (name: map (tool: "${name}__${tool}") scryerAppTools) (
        lib.filter (name: lib.hasPrefix "claw-scryer-" name) (lib.attrNames person.mcpServers)
      )
      ++ (person.extraToolPermissions or [ ]);
      deny = [
        "group:runtime"
        "web_search"
      ];
      sessions.visibility = "agent";
      agentToAgent = person.agentToAgent or { enabled = false; };
      codeMode.enabled = false;
      fs.workspaceOnly = true;
      elevated.enabled = false;
    };
    update.checkOnStart = false;
    logging.file = "/var/lib/openclaw/logs/openclaw.log";
  };
}
