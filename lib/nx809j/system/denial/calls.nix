# Calls (GPUI, Rust), denial-apps' phone and contacts app: `calls` dials,
# answers, holds and ends the modem's call through dmail's org.dmail.Voice1
# on the system bus (simon is in the dmail group), and mutes or moves the
# call to the speaker through callaudio's org.callaudio.CallAudio1 on the
# session bus. Contacts are the vCards in $XDG_DATA_HOME/contacts; the call
# log is dmail's. Its desktop id, org.denialwm.Calls, is Denial's default
# lockScreen.callsApp. Built from the same denial-apps commit as Settings
# and with the same GPUI (gpui.nix), for aarch64.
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
  # Camera's braun crate: the root workspace names it by path, so Cargo
  # needs it to resolve, though Calls does not use it.
  phonewaveSource,
}:
let
  # denial-apps finds gpui and phonewave beside itself.
  source = runCommand "denial-calls-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
    cp -R ${phonewaveSource} $out/phonewave
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies, as for
  # Settings, Markup and Tasks.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
in
rustPlatform.buildRustPackage {
  pname = "denial-calls";
  version = "0.1.0-${denialAppsSource.shortRev or "source"}";
  src = source;
  sourceRoot = "denial-calls-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "calls"
  ];
  # The tests run where the denial-apps work happens (cargo test on aka).
  doCheck = false;
  cargoLock = {
    lockFile = "${denialAppsSource}/Cargo.lock";
    allowBuiltinFetchGit = true;
  };
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    fontconfig
    freetype
    libxkbcommon
    wayland
  ];
  # Upstream's entry runs the developer's ~/.local/bin/calls; the launcher
  # and calls-manager start the store path instead.
  postInstall = ''
    assets=apps/calls
    install -Dm644 "$assets/org.denialwm.Calls.desktop" "$out/share/applications/org.denialwm.Calls.desktop"
    substituteInPlace "$out/share/applications/org.denialwm.Calls.desktop" \
      --replace-fail 'Exec=/home/logix/.local/bin/calls' "Exec=$out/bin/calls"
    install -Dm644 "$assets/org.denialwm.Calls.png" "$out/share/icons/hicolor/512x512/apps/org.denialwm.Calls.png"
    install -Dm644 LICENSE.md "$out/share/licenses/denial-calls/LICENSE.md"
  '';
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} "$out/bin/calls"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/bin/calls
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    grep -qaF org.dmail.Voice1 "$program"
    grep -qxF "Exec=$out/bin/calls" "$out/share/applications/org.denialwm.Calls.desktop"
    ! grep -qF /home/ "$out/share/applications/org.denialwm.Calls.desktop"
    test -s "$out/share/icons/hicolor/512x512/apps/org.denialwm.Calls.png"
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial's phone and contacts app";
    homepage = "https://github.com/denialwm/denial-apps/tree/main/apps/calls";
    license = lib.licenses.gpl3Plus;
    mainProgram = "calls";
    platforms = [ "aarch64-linux" ];
  };
}
