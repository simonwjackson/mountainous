{
  lib,
  rustPlatform,
  phonewave,
}:
let
  src = "${phonewave}/services/camera/braun";
in
rustPlatform.buildRustPackage {
  pname = "braun";
  version = "0.1.0-unstable-2026-11-14";
  src = phonewave;
  # The calibration test reads the device configs from the repository root.
  sourceRoot = "source/services/camera/braun";
  cargoLock.lockFile = "${src}/Cargo.lock";

  postPatch = ''
    substituteInPlace src/profile.rs \
      --replace-fail /usr/share/braun/sensors "$out/share/braun/sensors"
    # loopback.toml is read by braun-loopback, not a sensor calibration.
    substituteInPlace src/profile.rs \
      --replace-fail 'let calibration: Calibration = toml::from_str(&text)' '
                if path.file_name().is_some_and(|name| name == "loopback.toml") {
                    continue;
                }
                let calibration: Calibration = toml::from_str(&text)'
  '';

  postInstall = ''
    install -Dm644 -t "$out/share/braun/sensors" sensors/*.toml
    install -Dm644 packaging/braun.service "$out/lib/systemd/system/braun.service"
    install -Dm644 packaging/braun-loopback.service "$out/lib/systemd/user/braun-loopback.service"
    install -Dm644 packaging/org.braun.service "$out/share/dbus-1/system-services/org.braun.service"
    install -Dm644 packaging/org.braun.conf "$out/share/dbus-1/system.d/org.braun.conf"
    substituteInPlace "$out/lib/systemd/system/braun.service" \
      "$out/lib/systemd/user/braun-loopback.service" \
      "$out/share/dbus-1/system-services/org.braun.service" \
      --replace-fail /usr/bin/ "$out/bin/"
    for bin in braun braunctl braun-loopback; do
      test -x "$out/bin/$bin"
    done
  '';

  meta = {
    description = "Phonewave camera service and V4L2 loopback bridge";
    homepage = "https://github.com/Reixo0/phonewave";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
    mainProgram = "braun";
  };
}
