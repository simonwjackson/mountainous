{
  lib,
  rustPlatform,
  phonewave,
}:
rustPlatform.buildRustPackage {
  pname = "steinerd";
  version = "0.1.0-unstable-2026-11-14";
  src = "${phonewave}/services/sensors/steinerd";
  cargoLock.lockFile = "${phonewave}/services/sensors/steinerd/Cargo.lock";

  postInstall = ''
    install -Dm644 packaging/steinerd.service $out/lib/systemd/system/steinerd.service
    install -Dm644 packaging/org.steinerd.service $out/share/dbus-1/system-services/org.steinerd.service
    install -Dm644 packaging/org.steinerd.conf $out/share/dbus-1/system.d/org.steinerd.conf
    substituteInPlace $out/lib/systemd/system/steinerd.service \
      $out/share/dbus-1/system-services/org.steinerd.service \
      --replace-fail /usr/bin/steinerd "$out/bin/steinerd"
  '';

  meta = {
    description = "Phonewave service for Qualcomm sensors over QRTR";
    homepage = "https://github.com/Reixo0/phonewave";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
    mainProgram = "steinerd";
  };
}
