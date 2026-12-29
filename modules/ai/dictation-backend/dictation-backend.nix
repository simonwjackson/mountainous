# Speech to text on a graphics card: whisper.cpp's server with CUDA, on loopback, and its tailnet name `dictate`.
# Ported from `unified`. The decisions, with the measurements: docs/decisions/dictation.md.
{ inputs, ... }:
{
  nixos.modules.dictation-backend =
    {
      config,
      lib,
      pkgs,
      enrolled,
      ...
    }:
    let
      cfg = config.mountainous.features.dictation-backend;
      name = "dictation-backend";
      whisper = (pkgs.whisper-cpp.override { cudaSupport = true; }).overrideAttrs (old: {
        # Upstream lets anyone who reaches the port load another model file.
        patches = (old.patches or [ ]) ++ [ ./disable-model-load-endpoint.patch ];
        # Only this card's kind; nixpkgs builds for every one.
        cmakeFlags = (old.cmakeFlags or [ ]) ++ [
          (lib.cmakeFeature "CMAKE_CUDA_ARCHITECTURES" cfg.cudaArchitecture)
        ];
      });
    in
    {
      options.mountainous.features.dictation-backend = {
        cudaArchitecture = lib.mkOption {
          type = lib.types.strMatching "[0-9]+";
          example = "86";
          description = "The card's CUDA compute capability, without the dot.";
        };
        modelFile = lib.mkOption {
          type = lib.types.path;
          default = inputs.whisper-large-v3-turbo-model;
          defaultText = "Whisper large-v3-turbo";
          description = "Whisper model in GGML form.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 8178;
        };
        audioContext = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1500;
          description = "Whisper's audio context: 1500 is all of it, 30 s.";
        };
      };

      config = {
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
          description = "Speech to text for dictation";
          after = [ "network.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            User = name;
            Group = name;
            StateDirectory = name;
            StateDirectoryMode = "0700";
            WorkingDirectory = "/var/lib/${name}";
            ExecStart = lib.escapeShellArgs [
              "${whisper}/bin/whisper-server"
              "--model"
              "${cfg.modelFile}"
              "--host"
              "127.0.0.1"
              "--port"
              (toString cfg.port)
              "--language"
              "en"
              "--flash-attn"
              "--inference-path"
              "/v1/audio/transcriptions"
              "--audio-ctx"
              (toString cfg.audioContext)
            ];
            Restart = "on-failure";
            RestartSec = "5s";
            UMask = "0077";
            MemoryMax = "8G";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            ProtectHostname = true;
            ProtectClock = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectControlGroups = true;
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_UNIX"
            ];
            RestrictNamespaces = true;
            LockPersonality = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            RemoveIPC = true;
          };
        };
        # The name joins with the fleet's credentials, which only an enrolled host has.
        mountainous.tailnetNames.dictate = lib.mkIf enrolled {
          description = "Dictation tailnet name";
          backend = "http://127.0.0.1:${toString cfg.port}";
          after = [ "${name}.service" ];
        };
      };
    };
}
