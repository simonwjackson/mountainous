# Moreland (github adiimanav/moreland): streams a Wayland output to the
# Moreland Android app on a tablet over ADB, and returns the tablet's touch
# and pen as uinput devices. Here it is built for asama's hardware path only:
#
#   Denial output --ext-image-copy-capture (LINEAR XR24 DMA-BUF)--> Adreno
#   GLES shader (RGB -> NV12, into a V4L2 buffer exported with EXPBUF) -->
#   Iris HEVC encoder (/dev/video1) --> ADB --> tablet MediaCodec decoder.
#
# No raw frame is mapped, copied or converted on the CPU. The wrapper forces
# MORELAND_ENCODER=iris and gives GStreamer no plugins, so the x264/x265
# software paths that the patches keep for other hosts cannot load.
#
# The patches come from the nx809j-denial-vm spikes (2026-11-26/27), in
# order: Denial/labwc attach, ADB, HEVC, VA-API low power, Hyprland touch,
# Iris DMA-BUF backend, pacing and presentation timing. See ./README.md.
{
  lib,
  src,
  applyPatches,
  rustPlatform,
  pkg-config,
  makeWrapper,
  libgbm,
  libglvnd,
  libdrm,
  wayland,
  gst_all_1,
  android-tools,
}:
rustPlatform.buildRustPackage {
  pname = "moreland";
  version = "0.3.0-unstable-iris";
  # Vendor against the patched lock file as well as compiling the patched source.
  src = applyPatches {
    name = "moreland-source-patched";
    inherit src;
    patches = [
      ./patches/moreland-ext-shm-x264.patch
      ./patches/moreland-denial-static-output.patch
      ./patches/moreland-remote-adb.patch
      ./patches/moreland-hevc.patch
      ./patches/moreland-va-lowpower.patch
      ./patches/moreland-hyprland-touch.patch
      ./patches/moreland-shm-xbgr.patch
      ./patches/moreland-v4l2-controls.patch
      ./patches/moreland-iris-dmabuf.patch
      ./patches/moreland-iris-pacing.patch
      ./patches/moreland-iris-presentation.patch
      ./patches/moreland-denial-output-lease.patch
      ./patches/moreland-denial-output-scale.patch
    ];
  };
  cargoHash = "sha256-2t9UxoVEoh4FJFDFrCamwa6ywO9TMMPj8aOX8x64mmc=";
  buildFeatures = [ "iris" ];
  cargoBuildFlags = [
    "--package"
    "daemon"
    "--package"
    "capture"
  ];
  doCheck = true;
  cargoTestFlags = [
    "--package"
    "daemon"
  ];
  nativeBuildInputs = [
    pkg-config
    makeWrapper
  ];
  buildInputs = [
    libgbm
    libdrm
    libglvnd
    wayland
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];

  postFixup = ''
    wrapProgram "$out/bin/moreland" \
      --prefix PATH : ${lib.makeBinPath [ android-tools ]} \
      --set MORELAND_ENCODER iris \
      --set GST_PLUGIN_SYSTEM_PATH_1_0 ""
  '';

  meta = {
    description = "Stream a Wayland output to an Android tablet over USB (Iris hardware encoder)";
    homepage = "https://github.com/adiimanav/moreland";
    license = lib.licenses.asl20;
    mainProgram = "moreland";
    platforms = [ "aarch64-linux" ];
  };
}
