# speechd, Phonewave's dictation service (services/speech/speechd):
# org.denialwm.Speech1 on the session bus. It opens the mic through
# pw-record only while dictating, and runs an ordered stack of engines from
# ~/.config/speechd/engines.toml; without that file, Moonshine Medium on the
# CPU. The Moonshine library and models are baked in as default paths
# (SPEECHD_MOONSHINE_LIB, SPEECHD_MODELS override them at run time), and so
# is speechd's whisper.cpp shim (shim/whisper-shim.c), built here against
# nixpkgs' whisper-cpp (SPEECHD_WHISPER_LIB). Whisper models are the
# user's: ~/.local/share/speechd/models.
{
  lib,
  rustPlatform,
  makeWrapper,
  pkg-config,
  dbus,
  whisper-cpp,
  vosk,
  sherpa-onnx,
  pipewire,
  moonshine-voice,
  moonshine-models,
  phonewaveSource,
}:
let
  crate = "${phonewaveSource}/services/speech/speechd";
in
rustPlatform.buildRustPackage {
  pname = "speechd";
  version = "0.1.0-${phonewaveSource.shortRev or "source"}";
  src = crate;
  cargoLock.lockFile = "${crate}/Cargo.lock";
  nativeBuildInputs = [
    makeWrapper
    pkg-config
  ];
  buildInputs = [
    whisper-cpp
    sherpa-onnx
  ];
  # tests/dbus.rs runs speechd on a private bus.
  nativeCheckInputs = [ dbus ];
  env = {
    SPEECHD_MOONSHINE_LIB = "${moonshine-voice}/lib/libmoonshine.so";
    SPEECHD_MODELS = "${moonshine-models}";
    SPEECHD_WHISPER_LIB = "${placeholder "out"}/lib/speechd/libspeechd-whisper.so";
    SPEECHD_VOSK_LIB = "${vosk}/lib/libvosk.so";
    SPEECHD_SHERPA_LIB = "${placeholder "out"}/lib/speechd/libspeechd-sherpa.so";
  };
  postBuild = ''
    # ggml's CPU backends: per-Arm-level variants in bin/ (GGML_CPU_ALL_VARIANTS)
    # or one generic library in lib/.
    ggml=$(pkg-config --variable=prefix whisper)/bin
    ls $ggml/libggml-cpu*.so >/dev/null 2>&1 || ggml=$(pkg-config --variable=libdir whisper)
    $CC -O2 -Wall -Wextra -Werror -shared -fPIC shim/whisper-shim.c \
      -o libspeechd-whisper.so $(pkg-config --cflags --libs whisper) \
      -DSW_GGML_DIR="\"$ggml\""
    # The sherpa-onnx shim (shim/sherpa-shim.c), against nixpkgs' sherpa-onnx.
    $CC -O2 -Wall -Wextra -Werror -shared -fPIC shim/sherpa-shim.c \
      -o libspeechd-sherpa.so -I${sherpa-onnx}/include -L${sherpa-onnx}/lib \
      -lsherpa-onnx-c-api -Wl,-rpath,${sherpa-onnx}/lib
  '';
  postInstall = ''
    install -Dm755 libspeechd-whisper.so $out/lib/speechd/libspeechd-whisper.so
    install -Dm755 libspeechd-sherpa.so $out/lib/speechd/libspeechd-sherpa.so
    install -Dm644 packaging/org.denialwm.Speech1.xml $out/share/dbus-1/interfaces/org.denialwm.Speech1.xml
    install -Dm644 packaging/speechd.service $out/lib/systemd/user/speechd.service
    install -Dm644 packaging/org.denialwm.Speech.service $out/share/dbus-1/services/org.denialwm.Speech.service
    substituteInPlace $out/lib/systemd/user/speechd.service $out/share/dbus-1/services/org.denialwm.Speech.service \
      --replace-fail /usr/bin/speechd $out/bin/speechd
  '';
  # pw-record from the same PipeWire the system runs; a caller's own stays first.
  postFixup = ''
    wrapProgram $out/bin/speechd --suffix PATH : ${lib.makeBinPath [ pipewire ]}
  '';
  # The baked paths point at a loadable library and a full model folder.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -f ${moonshine-models}/medium-streaming-en/tokenizer.bin
    # Only Medium is part of the system; Small is a download.
    test ! -e ${moonshine-models}/small-streaming-en
    grep -qF ${moonshine-voice}/lib/libmoonshine.so $out/bin/.speechd-wrapped
    grep -qF ${pipewire}/bin $out/bin/speechd
    grep -qF "$out/bin/speechd" $out/lib/systemd/user/speechd.service
    # The shim is baked in, finds libwhisper, and exports ABI 1.
    grep -qF $out/lib/speechd/libspeechd-whisper.so $out/bin/.speechd-wrapped
    ! ldd $out/lib/speechd/libspeechd-whisper.so | grep -q 'not found'
    nm -D $out/lib/speechd/libspeechd-whisper.so | grep -q ' T sw_abi$'
    grep -qF ${vosk}/lib/libvosk.so $out/bin/.speechd-wrapped
    grep -qF $out/lib/speechd/libspeechd-sherpa.so $out/bin/.speechd-wrapped
    ! ldd $out/lib/speechd/libspeechd-sherpa.so | grep -q 'not found'
    nm -D $out/lib/speechd/libspeechd-sherpa.so | grep -q ' T ss_abi$'
    runHook postInstallCheck
  '';
  passthru = {
    inherit
      moonshine-voice
      moonshine-models
      whisper-cpp
      vosk
      sherpa-onnx
      phonewaveSource
      ;
  };
  meta = {
    description = "Dictation service for Denial: microphone to text, on device or remote";
    homepage = "https://github.com/recompithecus/phonewave/tree/local/speechd/services/speech/speechd";
    license = lib.licenses.mit;
    mainProgram = "speechd";
    platforms = [
      "aarch64-linux"
      "x86_64-linux"
    ];
  };
}
