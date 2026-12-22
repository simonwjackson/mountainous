# Vosk's C library (libvosk.so, Kaldi inside) from upstream's release
# archive: Vosk is not in nixpkgs, and building it means building its Kaldi
# fork and OpenBLAS. 0.3.45 is the last release with plain library zips.
{
  lib,
  stdenv,
  fetchurl,
  unzip,
  autoPatchelfHook,
}:
let
  version = "0.3.45";
  archives = {
    aarch64-linux = {
      name = "linux-aarch64";
      hash = "sha256-ReldN3Vd6wdWjnlJfX/rqMA67lqeBx3ymWGqAj/ZRUE=";
    };
    x86_64-linux = {
      name = "linux-x86_64";
      hash = "sha256-u9yO2FxDl59kQxQoiXcOqVy/vFbP+1xdzXOvqHXF+7I=";
    };
  };
  archive =
    archives.${stdenv.hostPlatform.system}
      or (throw "vosk: no release archive for ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "vosk";
  inherit version;
  src = fetchurl {
    url = "https://github.com/alphacep/vosk-api/releases/download/v${version}/vosk-${archive.name}-${version}.zip";
    inherit (archive) hash;
  };
  sourceRoot = "vosk-${archive.name}-${version}";
  nativeBuildInputs = [
    autoPatchelfHook
    unzip
  ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 libvosk.so $out/lib/libvosk.so
    install -Dm644 vosk_api.h $out/include/vosk_api.h
    runHook postInstall
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    ! ldd $out/lib/libvosk.so | grep -q 'not found'
  '';
  meta = {
    description = "Vosk offline speech recognition (C library)";
    homepage = "https://github.com/alphacep/vosk-api";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames archives;
  };
}
