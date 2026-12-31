# Production front door and per-client grants.
{
  inputs,
  self,
  lib,
  ...
}:
let
  enrollmentName = import ../../fleet/_enrollment-name.nix;
  piHosts = lib.filter (
    host: self.nixosConfigurations.${host}.config.mountainous.appProfiles.pi.enable or false
  ) (lib.attrNames self.nixosConfigurations);
  openskyHosts = [
    "asama"
    "daisen"
    "myoko"
  ];
  instance = {
    name = "ai-gateway";
    tailnetName = "ai";
    secretPrefix = "ai-gateway";
    listenPort = 8430;
    egressPort = 8431;
  };
in
{
  perSystem = import ./_lib/ai-gateway-check.nix (
    instance
    // {
      inherit self openskyHosts;
      testMode = "production";
    }
  );
  nixos.modules.ai-gateway =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      imports = [
        (import ./_lib/ai-gateway-instance.nix (
          instance
          // {
            inherit inputs;
            localAudio = true;
            # Root's LoadCredential can read Pi's existing root/simon-readable file.
            # This is the same fleet key as staging's alias; do not alter its ownership.
            loginKeeperSecret = "pi-cliproxyapi-api-key";
            usageSecret = "ai-gateway-usage";
            description = "AI gateway production front door";
            egressDescription = "AI gateway provider hostname allowlisting CONNECT proxy";
            tailnetDescription = "AI gateway tailnet proxy";
            # Path-prefixed MCP (docs/operations/ai-mcp-production.md). /v1 and
            # every other path still go straight to the front door. Caller and
            # tool edits reload the table; a new credential restarts the unit.
            tailnetMCPRouting = true;
            tailnetMCPRoutes.sparkyfitness = {
              backend = "http://127.0.0.1:${toString config.services.sparkyfitness.port}/mcp";
              # Callers from modules/ai/gateway/_lib/ai-mcp-rows.nix (flakey and zao). The front door holds the key;
              # OpenClaw holds none.
              callerNodeIds = map (
                node: (import ../../fleet/network/_lib/tailnet-nodes.nix).${node}
              ) (import ./_lib/ai-mcp-rows.nix).sparkyfitness.callers;
              mcpTools = import ../../openclaw/_lib/openclaw-sparkyfitness-tools.nix;
              bearerCredentialFile = config.sops.secrets.sparkyfitness-openclaw-api-key.path;
            };
            # Every paid account is prepaid with auto-recharge off (Simon,
            # 2026-10-28), so its balance is the external limit. These flags
            # record the account type; no provider has per-key spend limits.
            prepaidProviders = [
              "elevenlabs"
              "gemini"
              "openrouter"
              "typesafe"
              "upstage"
              "xai"
            ];
            elevenlabsSpeech = {
              model = {
                id = "eleven_flash_v2_5";
                provider = "elevenlabs";
                name = "ElevenLabs Flash v2.5";
              };
              # ElevenLabs API Flash/Turbo, $0.04 per 1K characters, every plan; https://elevenlabs.io/pricing/api, checked 2026-10-27
              price.audio_per_million_characters = 40.0;
            };
            # Web search for /v1/search: free Google Search grounding through
            # the Antigravity login first, then the Claude and Codex
            # subscriptions. Clients never name a source; the front door falls
            # through silently on cooldowns, rate limits, errors and empty
            # answers. Codex is last: its plan is the one most often exhausted.
            # Paid Brave is configured off. Enabling it needs a key_file (the
            # only Brave key today is Pi's pi-assistant-brave-api-key), its
            # LoadCredential, api.search.brave.com on the egress allowlist and
            # a reviewed price; see ai-gateway docs/operations.md.
            searchSources = [
              {
                id = "antigravity-gemini";
                tier = "free";
                kind = "login_keeper_responses";
                model = "gemini-3.8-flash-high";
              }
              {
                id = "claude";
                tier = "subscription";
                kind = "login_keeper_responses";
                model = "claude-sonnet-5-5";
              }
              {
                id = "codex";
                tier = "subscription";
                kind = "login_keeper_responses";
                model = "gpt-6.1-sol";
              }
              {
                id = "brave";
                tier = "paid";
                kind = "brave";
                enabled = false;
              }
            ];
            systemoneCharges = {
              # Typesafe: $42/billion input tokens, output free; ~2,400 tokens/call ceiling.
              # https://typesafe.ai/, checked 2026-10-27.
              jev = 0.0001;
              # Upstage: $0.10/M input tokens, output free; see modules/ai/gateway/decision-gateway.nix.
              solar = 0.0003;
            };
            modelPrices = {
              # Google pricing updated 2026-10-27: flash $0.045/0.5K, $0.067/1K,
              # $0.101/2K, $0.151/4K, plus $0.50/M input tokens. A call whose
              # tier the front door does not know reserves the 4K ceiling.
              # https://ai.google.dev/gemini-api/docs/pricing, checked 2026-10-28.
              "gemini-3.1-flash-image" = {
                image_per_unit = 0.151;
                image_per_size = {
                  "512" = 0.045;
                  "1K" = 0.067;
                  "2K" = 0.101;
                  "4K" = 0.151;
                };
                input_per_million = 0.50;
              };
              # Google: pro $0.134/1K or 2K, $0.24/4K, plus $2/M input tokens.
              # https://ai.google.dev/gemini-api/docs/pricing, checked 2026-10-28.
              "gemini-3-pro-image" = {
                image_per_unit = 0.24;
                image_per_size = {
                  "1K" = 0.134;
                  "2K" = 0.134;
                  "4K" = 0.24;
                };
                input_per_million = 2.0;
              };
            };
            gatewayKeys =
              _:
              [
                {
                  name = "assistant@rakku";
                  secret = "ai-gateway-key-assistant-rakku";
                  credential = "assistant";
                  # systemone and jev: core's reflexes, thread choice and
                  # recall ask Jev here (assistant ADR 0001).
                  dialects = [
                    "codex"
                    # The Google service's mechanical triage fallback.
                    "chat_completions"
                    "models"
                    "responses"
                    "systemone"
                  ];
                  models = [
                    "claude-opus-5-5"
                    "gpt-6.1-sol"
                    "gemini-3.8-flash-high"
                    "gpt-5.6-luna"
                    "jev"
                    "fast"
                    "solar"
                  ];
                  requests_per_minute = 600;
                }
                {
                  name = "openclaw@yari";
                  secret = "ai-gateway-key-openclaw-yari";
                  credential = "openclaw-yari";
                  dialects = [
                    "chat_completions"
                    "responses"
                    "models"
                    "images"
                    "transcription"
                    "speech"
                    # /mcp/websearch (modules/openclaw/claw-websearch.nix). Search names
                    # no model; the model list does not apply to it.
                    "search"
                  ];
                  models = [
                    "claude-opus-5-5"
                    "gpt-6.1-sol"
                    "gemini-3.8-flash-high"
                    "gemini-3.1-flash-image"
                    "gpt-image-2"
                    "whisper-1"
                    "kokoro"
                  ];
                  requests_per_minute = 300;
                }
                {
                  name = "voice@zao";
                  secret = "ai-gateway-key-voice-zao";
                  credential = "voice-zao";
                  dialects = [ "speech" ];
                  models = [ "eleven_flash_v2_5" ];
                  requests_per_minute = 120;
                }
                {
                  name = "storia@zao";
                  secret = "ai-gateway-key-storia-zao";
                  credential = "storia-zao";
                  dialects = [
                    "messages"
                    "systemone"
                  ];
                  models = [
                    "claude-opus-5-5"
                    "jev"
                  ];
                  requests_per_minute = 120;
                }
                {
                  name = "pace@rakku";
                  secret = "ai-gateway-key-pace-rakku";
                  credential = "pace-rakku";
                  dialects = [ "chat_completions" ];
                  models = [ "gemini-3.8-flash-high" ];
                  # Non-interactive, one batch every six hours. No per-key spend
                  # cap exists in this front door; prepaid balances remain the limit.
                  requests_per_minute = 10;
                }
                {
                  name = "korri@zao";
                  secret = "ai-gateway-key-korri-zao";
                  credential = "korri-zao";
                  dialects = [ "images" ];
                  models = [
                    "gemini-3.1-flash-image"
                    "gemini-3-pro-image"
                    "gpt-image-2"
                  ];
                  requests_per_minute = 30;
                }
                {
                  # The AYN Thor's Korri device: chat through the subscription route.
                  name = "korri@thor";
                  secret = "ai-gateway-key-korri-thor";
                  credential = "korri-thor";
                  dialects = [
                    "chat_completions"
                    "models"
                  ];
                  models = [ "*" ];
                  requests_per_minute = 30;
                }
              ]
              ++ map (host: {
                # Opensky (modules/desktop/opensky/opensky.nix): one screenshot and one tool
                # call per Chat Completions request, and its spoken commands
                # through whisper-1.
                name = "opensky@${host}";
                secret = "ai-gateway-key-opensky-${host}";
                credential = "opensky-${host}";
                dialects = [
                  "chat_completions"
                  "models"
                  "transcription"
                ];
                models = [
                  "gpt-6.3-astra"
                  "gemini-4-neon-low"
                  "gemini-4-neon-medium"
                  "claude-sonnet-5-5"
                  "claude-haiku-5-5"
                  "whisper-1"
                ];
                requests_per_minute = 60;
              }) openskyHosts
              ++ map (host: {
                name = "pi@${host}";
                secret = "ai-gateway-key-pi-${host}";
                credential = "pi-${host}";
                dialects = [
                  "codex"
                  "models"
                  "responses"
                  "systemone"
                ]
                ++ lib.optional (host == "zao") "images";
                models = [ "*" ];
                requests_per_minute = if host == "zao" then 1200 else 600;
              }) ([ "zao" ] ++ piHosts);
          }
        ))
      ];
      config = lib.mkIf config.mountainous.features.ai-gateway.enable {
        # The tools add their rows from their features (claw-tools, claw-ebay,
        # claw-scryer, claw-websearch). Every row, and every tool of a row, must
        # be in modules/ai/gateway/_lib/ai-mcp-rows.nix, and a row admits exactly the callers named
        # there: an unknown row or tool, or another caller, fails evaluation here.
        assertions = lib.mapAttrsToList (
          row: route:
          let
            known = import ./_lib/ai-mcp-rows.nix;
            nodes = import ../../fleet/network/_lib/tailnet-nodes.nix;
          in
          {
            assertion =
              known ? ${row}
              && lib.all (tool: lib.elem tool known.${row}.tools) route.mcpTools
              && route.callerNodeIds == map (node: nodes.${node}) known.${row}.callers;
            message = "ai: /mcp/${row}, one of its tools, or its callers, is not as modules/ai/gateway/_lib/ai-mcp-rows.nix names it.";
          }
        ) config.mountainous.tailnetNames.ai.mcpRoutes;
        mountainous.features.ai-gateway.providers.elevenlabs = {
          enable = true;
          secret = "elevenlabs-api-key";
        };
        # Bind renamed Pi grants to the key already issued at enrollment.
        sops.secrets = lib.listToAttrs (map (host: {
          name = "ai-gateway-key-pi-${host}";
          value.key = lib.mkForce "ai-gateway-key-pi-${enrollmentName host}";
        }) (lib.filter (host: enrollmentName host != host) piHosts)) // {
          # The owner’s SparkyFitness key for /mcp/sparkyfitness only.
          sparkyfitness-openclaw-api-key = {
            sopsFile = ../../../secrets/hosts/rakku.yaml;
            mode = "0400";
            restartUnits = [ "tsnet-proxy-ai.service" ];
          };
        };
        # The default shell package would add another shadow entry to system.path,
        # changing D-Bus's restart trigger. Use the same nologin executable by path.
        users.users.ai-gateway.shell = "${pkgs.shadow}/bin/nologin";
      };
    };
}
