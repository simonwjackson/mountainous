# denial-sounds, Phonewave's player of Denial's own tones and of a person's
# (services/audio/sounds). The tones are code in it, not files. Each kind has
# its volume in Denial's settings, whatever the media volume is: an output
# that is lower is raised for the sound and put back.
#
# Who starts it, by name from the PATH or as Settings does (settings.nix):
#
# - denial-clockd, for an alarm (clock-messages.nix). Without it an alarm
#   plays under the media volume, and is silent when that is 0.
# - deniald, for a notification's tone (sound.notificationTone).
# - Settings > Sound, to list the tones and try one.
{
  lib,
  rustPlatform,
  libopus,
  libpulseaudio,
  phonewaveSource,
}:
let
  # It is built from the whole tree: its decoder is the crate beside it.
  crate = "services/audio/sounds";
in
rustPlatform.buildRustPackage {
  pname = "denial-sounds";
  version = "0.1.0-${phonewaveSource.shortRev or "source"}";
  src = phonewaveSource;
  cargoRoot = crate;
  buildAndTestSubdir = crate;
  cargoLock.lockFile = "${phonewaveSource}/${crate}/Cargo.lock";
  postInstall = ''
    install -Dm644 ${crate}/LICENSE $out/share/licenses/denial-sounds/LICENSE
  '';
  # Opened with dlopen: PipeWire's PulseAudio, and Opus for such a file.
  postFixup = ''
    patchelf --add-rpath ${
      lib.makeLibraryPath [
        libpulseaudio
        libopus
      ]
    } $out/bin/denial-sounds
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    ${import ./opened-libraries.nix {
      program = "$out/bin/denial-sounds";
      libraries = [
        "libpulse.so.0"
        "libopus.so.0"
      ];
    }}
    runHook postInstallCheck
  '';
  passthru = { inherit phonewaveSource; };
  meta = {
    description = "Makes and plays Denial's ringtones, notification sounds and alarms";
    homepage = "https://github.com/denialwm/phonewave/tree/main/services/audio/sounds";
    license = lib.licenses.mit;
    mainProgram = "denial-sounds";
    platforms = lib.platforms.linux;
  };
}
