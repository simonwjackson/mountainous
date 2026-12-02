{
  lib,
  runCommand,
  rustPlatform,
  pkg-config,
  patchelf,
  fontconfig,
  freetype,
  libxkbcommon,
  libglvnd,
  vulkan-loader,
  wayland,
  phonewave,
  denialApps,
  gpuiTouch,
}:
let
  src = runCommand "denial-camera-source" { } ''
    mkdir -p "$out"
    cp -r ${denialApps} "$out/denial-apps"
    # Denial Apps recorded an older GPUI dependency graph.
    chmod u+w "$out/denial-apps" "$out/denial-apps/Cargo.lock"
    patch -d "$out/denial-apps" -p1 < ${./gpui-touch-lock.patch}
    cp -r ${gpuiTouch} "$out/gpui-touch"
    cp -r ${phonewave} "$out/phonewave"
  '';
in
rustPlatform.buildRustPackage {
  pname = "denial-camera";
  version = "0.1.0-unstable-2026-11-30";
  inherit src;
  # Current GPUI implements IntoElement for every Element.
  patches = [ ./gpui-touch-compat.patch ];
  cargoRoot = "denial-apps";
  buildAndTestSubdir = "denial-apps";
  cargoHash = "sha256-3lUFWZ7ayKWufvgVDDgPLDwW5dax1nDr2rpYRJL1XHc=";
  cargoBuildFlags = [
    "--locked"
    "-p"
    "camera"
  ];
  cargoTestFlags = [
    "--locked"
    "-p"
    "camera"
  ];

  nativeBuildInputs = [
    pkg-config
    patchelf
  ];
  buildInputs = [
    fontconfig
    freetype
    libxkbcommon
  ];

  postInstall = ''
    mv "$out/bin/camera" "$out/bin/denial-camera"
    assets=denial-apps/apps/camera
    install -Dm644 "$assets/org.denialwm.Camera.desktop" "$out/share/applications/org.denialwm.Camera.desktop"
    substituteInPlace "$out/share/applications/org.denialwm.Camera.desktop" \
      --replace-fail 'Exec=/home/logix/.local/bin/camera' "Exec=$out/bin/denial-camera"
    install -Dm644 "$assets/org.denialwm.Camera.png" "$out/share/icons/hicolor/512x512/apps/org.denialwm.Camera.png"
    install -Dm644 denial-apps/LICENSE.md "$out/share/licenses/denial-camera/LICENSE.md"
  '';

  # GPUI opens these libraries dynamically. Keep the real executable name:
  # braun uses argv[0] as the app name in the privacy switches and indicator.
  postFixup = ''
    patchelf --add-rpath ${
      lib.makeLibraryPath [
        libglvnd
        vulkan-loader
        wayland
      ]
    } \
      "$out/bin/denial-camera"
  '';

  meta = {
    description = "Denial Camera app for Phonewave's braun service";
    homepage = "https://github.com/Reixo0/denial-apps";
    license = {
      shortName = "SUL-1.0";
      fullName = "Sustainable Use License 1.0";
      free = false;
      redistributable = true;
    };
    platforms = [ "aarch64-linux" ];
    mainProgram = "denial-camera";
  };
}
