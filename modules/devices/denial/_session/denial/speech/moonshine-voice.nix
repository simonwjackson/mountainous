# Moonshine Voice's C library (libmoonshine.so + the ONNX Runtime 1.23.2 it
# was built against), from upstream's release archive. Upstream builds it
# with a vendored, LFS-tracked ORT; the release archive is their own build
# of the same tag, so it is used as is and only patched for the Nix store.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:
let
  version = "0.1.6";
  archives = {
    aarch64-linux = {
      name = "linux-arm64";
      hash = "sha256-HgqI8nxCjKtDWQzhY1/hIkBu+ecCNrWNB32vS5XPFiw=";
    };
    x86_64-linux = {
      name = "linux-x86_64";
      hash = "sha256-DmB0g41H8XSwGIUz8YGdUC83bnfcy3cd9cCTgHN7duw=";
    };
  };
  archive =
    archives.${stdenv.hostPlatform.system}
      or (throw "moonshine-voice: no release archive for ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "moonshine-voice";
  inherit version;
  src = fetchurl {
    url = "https://github.com/moonshine-ai/moonshine/releases/download/v${version}/moonshine-voice-${archive.name}.tar.gz";
    inherit (archive) hash;
  };
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    install -Dm644 include/moonshine-c-api.h $out/include/moonshine-c-api.h
    install -Dm755 lib/libmoonshine.so $out/lib/libmoonshine.so
    # Moonshine's own ONNX Runtime (1.23.2) gets its own soname. speechd also
    # loads sherpa-onnx, linked to nixpkgs' ONNX Runtime 1.24.4, into the same
    # process; with one soname the second library would get the first one's
    # runtime and fail ("version VERS_1.24.4 not found"). The two runtimes
    # export versioned symbols (VERS_1.23.2, VERS_1.24.4), so each library
    # binds its own.
    install -Dm755 lib/libonnxruntime.so.1 $out/lib/libonnxruntime-moonshine.so.1
    patchelf --set-soname libonnxruntime-moonshine.so.1 $out/lib/libonnxruntime-moonshine.so.1
    patchelf --replace-needed libonnxruntime.so.1 libonnxruntime-moonshine.so.1 $out/lib/libmoonshine.so
    runHook postInstall
  '';
  # libmoonshine finds its ORT beside itself ($ORIGIN) and libstdc++ in the store.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    for f in $out/lib/*.so*; do
      ! ldd "$f" | grep -q 'not found' || { ldd "$f"; exit 1; }
    done
    # Its runtime has its own soname, not the shared libonnxruntime.so.1.
    patchelf --print-needed $out/lib/libmoonshine.so | grep -qx libonnxruntime-moonshine.so.1
    ! patchelf --print-needed $out/lib/libmoonshine.so | grep -qx libonnxruntime.so.1
    runHook postInstallCheck
  '';
  meta = {
    description = "Moonshine Voice on-device speech recognition runtime (C API)";
    homepage = "https://github.com/moonshine-ai/moonshine";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames archives;
  };
}
