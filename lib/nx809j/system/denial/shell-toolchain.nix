# The release compiler for Denial's Flutter shell on aarch64: upstream's
# plugin build kit (usr/lib/denial/plugin-build-kit in the signed
# denial-plugin-manager package) with the Dart SDK its kit.json names.
#
# The kit is what Denial's plugin manager compiles shells with on an arm64
# machine: the pinned Flutter tool, the engine's own arm64 gen_snapshot,
# flutter_patched_sdk, impellerc and font-subset, and the Flutter tool's
# packages. It expects a system Dart SDK; the manager links that SDK into
# the kit (denial-apps libraries/denial-plugins/src/tools.rs, link_dart_sdk).
# This derivation does the same with the official SDK zip, so the kernel
# compiler is the Dart release the engine was built with.
{
  lib,
  stdenv,
  autoPatchelfHook,
  zstd,
  unzip,
  jq,
  # The denial-plugin-manager Pacman package.
  pluginManagerArchive,
  # dartsdk-linux-arm64-release.zip.
  dartSdk,
  # The Arch release the archive belongs to (package.nix holds both).
  version,
  releaseRevision,
}:
stdenv.mkDerivation {
  pname = "denial-shell-toolchain";
  inherit version;
  dontUnpack = true;
  dontConfigure = true;
  dontStrip = true;
  dontPatchShebangs = true;
  # Only the programs the build runs are patched; the kit's
  # libflutter_engine.so and libflutter_linux_gtk.so are only copied by the
  # Flutter tool and keep their Arch linkage.
  dontAutoPatchelf = true;
  nativeBuildInputs = [
    autoPatchelfHook
    zstd
    unzip
    jq
  ];
  buildInputs = [ stdenv.cc.cc.lib ];
  buildPhase = ''
    runHook preBuild
    mkdir -p "$out"
    tar --zstd --force-local -xf ${pluginManagerArchive} -C "$TMPDIR" usr/lib/denial/plugin-build-kit
    mv "$TMPDIR/usr/lib/denial/plugin-build-kit" "$out/kit"
    unzip -q ${dartSdk} -d "$out"
    kit="$out/kit"
    target=$(jq -er .engineTarget "$kit/kit.json")
    test "$target" = denial_linux_arm64_release
    test "$(jq -er .platform "$kit/kit.json")" = linux-arm64
    test "$(jq -er .identity.source_revision "$kit/kit.json")" = ${releaseRevision}
    test "$(cat "$out/dart-sdk/version")" = "$(jq -er .dartVersion "$kit/kit.json")"

    autoPatchelf "$out/dart-sdk/bin" "$out/dart-sdk/bin/utils" \
      "$kit/engine/out/$target/gen_snapshot" \
      "$kit/engine/out/$target/impellerc" \
      "$kit/engine/out/$target/font-subset"

    # As link_dart_sdk does.
    ln -s "$out/dart-sdk" "$kit/flutter/bin/cache/dart-sdk"
    ln -s "$out/dart-sdk" "$kit/engine/out/$target/dart-sdk"

    # The kit's flutter script compiles the tool on first use; do it once
    # here, with the stamp that script checks.
    export HOME="$TMPDIR/home"
    cache="$kit/flutter/bin/cache"
    "$out/dart-sdk/bin/dart" --snapshot-kind=kernel \
      --snapshot="$cache/flutter_tools.snapshot" \
      --packages="$kit/flutter/packages/flutter_tools/.dart_tool/package_config.json" \
      "$kit/flutter/packages/flutter_tools/bin/flutter_tools.dart"
    printf '%s' "$(cat "$out/dart-sdk/version" "$out/dart-sdk/revision")" \
      >"$cache/flutter_tools.snapshot.stamp"
    runHook postBuild
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME="$TMPDIR/home"
    "$out/dart-sdk/bin/dart" --version
    "$out/kit/engine/out/denial_linux_arm64_release/gen_snapshot" --version
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial ${version} plugin build kit with the Dart SDK it names (aarch64)";
    platforms = [ "aarch64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
