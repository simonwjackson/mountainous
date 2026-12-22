# Dictation's speech service: speechd (Phonewave's local/speechd,
# services/speech/speechd), org.denialwm.Speech1 on simon's session bus:
# the default provider of Denial's speech-v1 contract (denial's
# local/speech-contract, docs/protocol/speech-v1.md).
# The keyboard calls Start; speechd opens the mic (pw-record on the default
# source, "Built-in Audio Main microphone (AMIC1)") only while dictating
# and sends phrases back as signals. D-Bus activation starts it on the first
# call; it exits after 10 idle minutes, which frees the model (~0.75 GB).
#
# Engines: an ordered fallback stack. The system's, below in
# /etc/xdg/speechd/engines.toml (Simon, 2026-12-22): Parakeet TDT 0.6B v3
# first (25 European languages; on asama RTF 0.09-0.11, peak RSS 1.2-1.4 GB,
# 2026-12-22), Moonshine Medium second (English, RTF 0.17-0.25, 0.75 GB). A
# session keeps only the entries that speak its language. Both models are in
# the store, so the first dictation works offline. ~/.config/speechd/
# engines.toml, when it exists, replaces this list. Moonshine Small, Whisper,
# Vosk and Zipformer models are the user's downloads (DownloadModel, speechd's pinned
# catalogue) under ~/.local/share/speechd/models. A remote entry
# (OpenAI-compatible /v1/audio/transcriptions) reads its key from
# org.freedesktop.secrets; asama runs no Secret Service provider yet, so an
# entry with a key fails with engine-auth and the stack moves on. Entries
# without a key (a Tailscale-only server) work.
#
# speechd-try (one dictation from a shell, prints the signals) and
# speechd-bench (RTF and latency of a model on a WAV clip) are on PATH.
{
  config,
  pkgs,
  inputs,
  ...
}:
let
  moonshine-voice = pkgs.callPackage ./speech/moonshine-voice.nix { };
  moonshine-models = pkgs.callPackage ./speech/moonshine-models.nix { };
  # whisper.cpp with ggml built for Armv8.6 (dot product, i8mm, fp16).
  whisper-cpp = pkgs.callPackage ./speech/whisper-cpp-tuned.nix { };
  # Vosk's C library, upstream's release build (not in nixpkgs).
  vosk = pkgs.callPackage ./speech/vosk.nix { };
  # The default model: the download catalogue's archive and hash, as a
  # model folder with its model.toml.
  parakeet-v3 = pkgs.callPackage ./speech/parakeet-v3.nix { };
  speechd = pkgs.callPackage ./speech/speechd.nix {
    inherit
      moonshine-voice
      moonshine-models
      whisper-cpp
      vosk
      ;
    inherit (pkgs) sherpa-onnx;
    # The PipeWire the session runs, so pw-record matches the daemon.
    pipewire = config.services.pipewire.package;
    phonewaveSource = inputs.nx809j-phonewave;
  };
in
{
  environment.systemPackages = [ speechd ];
  # share/dbus-1/services/org.denialwm.Speech.service (activation) and
  # share/systemd/user/speechd.service (Type=dbus, the unit it activates).
  services.dbus.packages = [ speechd ];
  systemd.packages = [ speechd ];

  # The system's stack (speechd reads XDG_CONFIG_DIRS when the user has no
  # engines.toml). Prepacking stays on: Parakeet decodes 1.6x faster with it.
  environment.etc."xdg/speechd/engines.toml".text = ''
    [[engine]]
    name = "parakeet-v3"
    type = "model"
    model_dir = "${parakeet-v3}"

    [[engine]]
    name = "moonshine-medium"
    type = "moonshine"
    size = "medium"
  '';
}
