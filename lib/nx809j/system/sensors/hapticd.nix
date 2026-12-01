{
  lib,
  rustPlatform,
  pkg-config,
  udev,
  dbus,
  stdenv,
  phonewave,
}:
rustPlatform.buildRustPackage {
  pname = "hapticd";
  version = "0.1.0-unstable-2026-11-14";
  src = "${phonewave}/services/haptics/hapticd";
  cargoLock.lockFile = "${phonewave}/services/haptics/hapticd/Cargo.lock";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ udev ];
  # tests/dbus.rs starts `dbus-daemon --session`, which reads
  # /etc/dbus-1/session.conf; the build sandbox has none, so point it at
  # the package's own session configuration.
  preCheck = ''
    mkdir -p $TMPDIR/dbus-bin
    cat > $TMPDIR/dbus-bin/dbus-daemon <<'EOF'
    #!${stdenv.shell}
    for a; do shift; [ "$a" = --session ] || set -- "$@" "$a"; done
    exec ${dbus}/bin/dbus-daemon --config-file=${dbus}/share/dbus-1/session.conf "$@"
    EOF
    chmod +x $TMPDIR/dbus-bin/dbus-daemon
    export PATH=$TMPDIR/dbus-bin:$PATH
  '';

  postInstall = ''
    install -Dm644 packaging/hapticd.service $out/lib/systemd/system/hapticd.service
    install -Dm644 packaging/org.hapticd.service $out/share/dbus-1/system-services/org.hapticd.service
    install -Dm644 packaging/org.hapticd.conf $out/share/dbus-1/system.d/org.hapticd.conf
    substituteInPlace $out/lib/systemd/system/hapticd.service \
      $out/share/dbus-1/system-services/org.hapticd.service \
      --replace-fail /usr/bin/hapticd "$out/bin/hapticd"
  '';

  meta = {
    description = "Phonewave service for Linux vibration motors over D-Bus";
    homepage = "https://github.com/Reixo0/phonewave";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
    mainProgram = "hapticd";
  };
}
