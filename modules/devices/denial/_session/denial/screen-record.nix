# screen-record, Phonewave's screen recorder (services/screen/screen-record).
# Denial's shell (denial's local/screen-record) offers Record screen only
# when `screen-record` is on its PATH, and runs
# `screen-record capture --size N --fps 60 -- <ffmpeg arguments>`: frames
# come from Denial through ext-image-copy-capture-v1 in DMA-BUFs, the GPU
# (EGL on GBM, /dev/dri/renderD128) scales them, and ffmpeg encodes.
# Phonewave ships it as a Makefile and a cross-build script; nothing
# packaged it for Nix.
{
  lib,
  rustPlatform,
  makeWrapper,
  pkg-config,
  libgbm,
  libglvnd,
  ffmpeg,
  phonewaveSource,
  # `capture` uses the chip's H.264 encoder where it works, and ffmpeg's
  # libx264 where not (screen-record-hardware.patch). Without this, only the
  # plain `screen-record` does, which Denial's shell never runs.
  hardwareCapture ? false,
}:
let
  crate = "${phonewaveSource}/services/screen/screen-record";
in
rustPlatform.buildRustPackage (lib.optionalAttrs hardwareCapture { patches = [ ./screen-record-hardware.patch ]; } // {
  pname = "screen-record";
  version = "0.1.0-${phonewaveSource.shortRev or "source"}";
  src = crate;
  cargoLock.lockFile = "${crate}/Cargo.lock";
  nativeBuildInputs = [
    pkg-config
    makeWrapper
  ];
  # gbm-sys links libgbm; Wayland is the crates' own Rust client.
  buildInputs = [ libgbm ];
  # khronos-egl opens libEGL.so.1 with dlopen. The recorder starts `ffmpeg`
  # from PATH: the wrapper names one for a caller whose PATH has none, and
  # a caller's own ffmpeg stays first.
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath [ libglvnd ]} "$out/bin/screen-record"
    wrapProgram "$out/bin/screen-record" --suffix PATH : ${lib.makeBinPath [ ffmpeg ]}
  '';
  # libEGL is on the program's RUNPATH, the wrapper names ffmpeg, and
  # `capture` without ffmpeg arguments stops with its usage before it
  # opens Wayland or the GPU.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/bin/.screen-record-wrapped
    found=
    rpath=$(patchelf --print-rpath "$program")
    for dir in ''${rpath//:/ }; do
      [ -e "$dir/libEGL.so.1" ] && found=1 && break
    done
    [ -n "$found" ] || { echo "$program opens libEGL.so.1, not on its RUNPATH" >&2; exit 1; }
    grep -qF ${ffmpeg}/bin "$out/bin/screen-record"
    status=0
    "$out/bin/screen-record" capture 2>usage || status=$?
    test "$status" = 1
    grep -qF 'usage: screen-record capture' usage
    runHook postInstallCheck
  '';
  passthru = { inherit ffmpeg phonewaveSource hardwareCapture; };
  meta = {
    description = "Records the screen of a Denial phone or tablet";
    homepage = "https://github.com/denialwm/phonewave/tree/main/services/screen/screen-record";
    license = lib.licenses.mit;
    mainProgram = "screen-record";
    platforms = lib.platforms.linux;
  };
})
