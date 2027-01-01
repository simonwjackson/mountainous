# Clock (GPUI, Rust), denial-apps' alarms, world clock, timers and stopwatch,
# with its two services (apps/clock-service): denial-clockd, in simon's
# session, keeps the alarms and rings them; denial-clock-wake, a system
# service, arms the RTC and holds sleep off while one rings. The three look
# for each other beside themselves, so they share lib/denial-apps.
# clock-messages.nix runs the services. Built as Phone (phone.nix), for
# aarch64.
{
  lib,
  rustPlatform,
  runCommand,
  pkg-config,
  fontconfig,
  freetype,
  libglvnd,
  libxkbcommon,
  vulkan-loader,
  wayland,
  denialAppsSource,
  gpuiSource,
  # The root workspace names Camera's braun crate by path.
  phonewaveSource,
}:
let
  source = runCommand "denial-clock-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
    cp -R ${phonewaveSource} $out/phonewave
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
in
rustPlatform.buildRustPackage {
  pname = "denial-clock";
  version = "0.1.0-${denialAppsSource.shortRev or "source"}";
  src = source;
  sourceRoot = "denial-clock-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "clock"
    "-p"
    "clock-service"
  ];
  # The tests run where the denial-apps work happens (cargo test on aka).
  doCheck = false;
  cargoLock = {
    lockFile = "${denialAppsSource}/Cargo.lock";
    allowBuiltinFetchGit = true;
  };
  # NixOS has the zones in /etc/zoneinfo; without them each city shows UTC.
  postPatch = ''
    substituteInPlace libraries/denial-clock/src/tz.rs \
      --replace-fail 'Path::new("/usr/share/zoneinfo").join(zone)' 'Path::new("/etc/zoneinfo").join(zone)'
  '';
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    fontconfig
    freetype
    libxkbcommon
    wayland
  ];
  postInstall = ''
    apps=$out/lib/denial-apps
    install -d $apps
    mv $out/bin/clock $out/bin/denial-clockd $out/bin/denial-clock-wake $apps/
    ln --symbolic ../lib/denial-apps/clock $out/bin/denial-clock

    install -Dm644 apps/clock/org.denialwm.Clock.desktop -t $out/share/applications
    substituteInPlace $out/share/applications/org.denialwm.Clock.desktop \
      --replace-fail 'Exec=/home/logix/.local/bin/clock' "Exec=$apps/clock"
    # The icon, and the dark one the user can pick in Mix.
    install -Dm644 apps/clock/org.denialwm.Clock*.png -t $out/share/icons/hicolor/512x512/apps
    install -Dm644 LICENSE.md -t $out/share/licenses/denial-clock

    packaging=apps/clock-service/packaging
    install -Dm644 $packaging/denial-clockd.service -t $out/lib/systemd/user
    install -Dm644 $packaging/denial-clock-wake.service -t $out/lib/systemd/system
    install -Dm644 $packaging/org.denialwm.Clock1.service -t $out/share/dbus-1/services
    install -Dm644 $packaging/org.denialwm.ClockWake1.service -t $out/share/dbus-1/system-services
    install -Dm644 $packaging/org.denialwm.ClockWake1.conf -t $out/share/dbus-1/system.d
    for unit in $out/lib/systemd/*/*.service $out/share/dbus-1/*services/*.service; do
      substituteInPlace $unit --replace-fail /usr/lib/denial-apps $apps
    done
  '';
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} $out/lib/denial-apps/clock
  '';
  # clock-checked.nix checks what this gives.
  meta = {
    description = "Denial's alarms, world clock, timers and stopwatch";
    homepage = "https://github.com/denialwm/denial-apps/tree/main/apps/clock";
    license = lib.licenses.gpl3Plus;
    mainProgram = "denial-clock";
    platforms = [ "aarch64-linux" ];
  };
}
