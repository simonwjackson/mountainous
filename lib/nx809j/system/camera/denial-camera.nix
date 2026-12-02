{
  lib,
  runCommand,
  applyPatches,
  rustPlatform,
  pkg-config,
  patchelf,
  fontconfig,
  freetype,
  libxkbcommon,
  libglvnd,
  vulkan-loader,
  wayland,
  gst_all_1,
  pipewire,
  phonewave,
  denialApps,
  gpuiTouch,
}:
let
  patchedApps = applyPatches {
    name = "denial-apps-camera-video";
    src = denialApps;
    patches = [ ./denial-camera-video.patch ];
  };
  src = runCommand "denial-camera-source" { } ''
    mkdir -p "$out"
    cp -r ${patchedApps} "$out/denial-apps"
    cp -r ${gpuiTouch} "$out/gpui-touch"
    cp -r ${phonewave} "$out/phonewave"
  '';
in
rustPlatform.buildRustPackage {
  pname = "denial-camera";
  version = "0.1.0-unstable-2026-11-21";
  inherit src;
  cargoRoot = "denial-apps";
  buildAndTestSubdir = "denial-apps";
  cargoHash = "sha256-ed+5J+B7mU6P2tkuPwbLkPsbTUz52buzKa/yAWpkk2M=";
  cargoBuildFlags = [
    "--locked"
    "-p"
    "camera"
  ];
  doCheck = true;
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
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];

  # Embed the plugin search path instead of wrapping or renaming the binary:
  # PipeWire, like braun, must see it as denial-camera for privacy switches.
  env.DENIAL_CAMERA_GST_PLUGINS = lib.makeSearchPath "lib/gstreamer-1.0" [
    gst_all_1.gstreamer.out
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-ugly
    pipewire
  ];

  postInstall = ''
    mv "$out/bin/camera" "$out/bin/denial-camera"
    assets=denial-apps/apps/camera
    install -Dm644 "$assets/org.denialwm.Camera.desktop" "$out/share/applications/org.denialwm.Camera.desktop"
    substituteInPlace "$out/share/applications/org.denialwm.Camera.desktop" \
      --replace-fail 'Exec=/home/logix/.local/bin/camera' "Exec=$out/bin/denial-camera"
    install -Dm644 "$assets/org.denialwm.Camera.png" "$out/share/icons/hicolor/512x512/apps/org.denialwm.Camera.png"
    install -Dm644 denial-apps/LICENSE.md "$out/share/licenses/denial-camera/LICENSE.md"
    cp -r denial-apps/LICENSES "$out/share/licenses/denial-camera/LICENSES"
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
    homepage = "https://github.com/denialwm/denial-apps";
    license = lib.licenses.gpl3Plus;
    platforms = [ "aarch64-linux" ];
    mainProgram = "denial-camera";
  };
}
