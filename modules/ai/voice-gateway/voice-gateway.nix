# Speech, behind the tailnet name `voice`: OpenAI's audio API and live conversations. Dictation on the
# desktops, the assistants (through the front door on Rakku) and Vela use it. Kokoro speaks on the graphics card; what is
# said to it goes to dictation-backend beside it. The program is its own repository, model and voices included.
{ inputs, self, ... }:
{
  nixos.modules.voice-gateway =
    {
      config,
      enrolled,
      lib,
      pkgs,
      ...
    }:
    let
      name = "voice-gateway";
      port = 8792;
      dictation = config.mountainous.features.dictation-backend;
      assistant = self.nixosConfigurations.rakku.config.mountainous.features.pi-assistant;
      brainOf = person: "https://assistant.hummingbird-lake.ts.net/people/${person}/v1/chat/completions";
      # Vela and the watch expect these names for what the assistant streams beside its words.
      passthrough = kind: key: {
        field = "assistant_${kind}";
        event = "assistant.${kind}";
        inherit key;
      };
      settings = {
        # The assistant picks the conversation from these.
        forward_headers = [
          "X-Assistant-Session"
          "X-Assistant-Channel"
          "X-Assistant-Surface"
        ];
        # Any other page in a browser gets 403.
        origins = [
          "https://assistant.hummingbird-lake.ts.net"
          "https://vela.hummingbird-lake.ts.net"
        ];
        # Who has an assistant on Rakku can be asked for by name (?model=).
        brain = map (person: {
          name = person;
          url = brainOf person;
          model = "assistant";
        }) (lib.attrNames assistant.people);
        passthrough = [
          (passthrough "card" "card")
          (passthrough "ui" "ui")
          (passthrough "action" "action")
          (passthrough "enrichment" "enrichment")
        ];
        # The co-drivers speak through the front door on Rakku, and with Kokoro when it fails.
        speech = {
          gateway_url = "https://ai.hummingbird-lake.ts.net";
          gateway_key_file = "/run/credentials/${name}.service/ai-gateway-key";
          model = "eleven_flash_v2_5";
        };
        co_driver = [
          {
            name = "navigator";
            elevenlabs_voice = "pNInz6obpgDQGcFmaJgB";
            kokoro_voice = "af_bella";
          }
          {
            name = "companion";
            elevenlabs_voice = "21m00Tcm4TlvDq8ikWAM";
            kokoro_voice = "af_heart";
          }
          {
            name = "guide";
            elevenlabs_voice = "ErXwobaYiN019PkySvjV";
            kokoro_voice = "af_heart";
          }
        ];
      };
    in
    {
      users.groups.${name} = { };
      users.users.${name} = {
        isSystemUser = true;
        group = name;
        extraGroups = [
          "render"
          "video"
        ];
      };
      systemd.services.${name} = {
        description = "Speech to text, text to speech and live conversations";
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "dictation-backend.service"
        ];
        wantedBy = [ "multi-user.target" ];
        environment = {
          HOME = "/var/lib/${name}";
          VOICE_GATEWAY_PORT = toString port;
          VOICE_GATEWAY_BRAIN_URL = brainOf "simon";
          VOICE_GATEWAY_BRAIN_MODEL = "assistant";
          VOICE_GATEWAY_STT_URL = "http://127.0.0.1:${toString dictation.port}/v1/audio/transcriptions";
          VOICE_GATEWAY_CONFIG = "${(pkgs.formats.toml { }).generate "voice-gateway.toml" settings}";
        };
        serviceConfig = {
          User = name;
          Group = name;
          ExecStart = "${
            inputs.voice-gateway.packages.${pkgs.stdenv.hostPlatform.system}.default
          }/bin/voice-gateway";
          # The speech-only key of the front door. Without it the co-drivers speak with Kokoro.
          LoadCredential = lib.mkIf enrolled "ai-gateway-key:${config.sops.secrets.voice-gateway-ai-key.path}";
          StateDirectory = name;
          StateDirectoryMode = "0700";
          WorkingDirectory = "/var/lib/${name}";
          Restart = "on-failure";
          RestartSec = "5s";
          TimeoutStopSec = "20s";
          UMask = "0077";
          MemoryMax = "8G";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectKernelLogs = true;
          ProtectControlGroups = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
            # glibc asks the kernel for the addresses of the machine.
            "AF_NETLINK"
          ];
          RestrictSUIDSGID = true;
          LockPersonality = true;
        };
      };
      sops.secrets = lib.mkIf enrolled {
        voice-gateway-ai-key = {
          sopsFile = ../../../secrets/hosts/zao.yaml;
          mode = "0400";
          restartUnits = [ "${name}.service" ];
        };
      };
      mountainous.tailnetNames.voice = lib.mkIf enrolled {
        description = "Voice tailnet name";
        backend = "http://127.0.0.1:${toString port}";
        after = [ "${name}.service" ];
      };
    };
}
