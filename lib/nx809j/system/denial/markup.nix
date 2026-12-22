# Markup (GPUI, Rust), the screenshot editor of nutus's local/markup:
# `denial-markup`. Denial's screenshot preview card (denial's
# local/screenshot-preview) runs it from deniald's PATH for Edit and Share;
# the launcher lists it as any app. The same derivation builds
# `denial-redact` (nutus apps/redact, local/auto-private-check), which the
# card runs from PATH to check a new screenshot for private details, hide
# them and restore them; it needs no wrapper and opens ONNX Runtime only for
# --interactive, from /run/current-system/sw/lib. Built from flake input
# markup-source (Settings' denial-apps commit plus local/markup-auto-redact
# and local/auto-private-check), for
# aarch64, with its own GPUI: gpuiSource is
# flake input gpui-markup-source, Settings' GPUI plus two-finger pan and
# pinch (flake.nix, docs/asama.md).
{
  lib,
  rustPlatform,
  runCommand,
  makeWrapper,
  pkg-config,
  fontconfig,
  freetype,
  libglvnd,
  libxkbcommon,
  vulkan-loader,
  wayland,
  wl-clipboard,
  denialAppsSource,
  gpuiSource,
  # Camera's braun crate: the root workspace names it by path, so Cargo
  # needs it to resolve, though Markup does not use it.
  phonewaveSource,
}:
let
  # denial-apps finds gpui and phonewave beside itself.
  source = runCommand "denial-markup-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    chmod u+w $out/denial-apps
    cp -f ${./markup.Cargo.lock} $out/denial-apps/Cargo.lock
    cp -R ${gpuiSource} $out/gpui
    cp -R ${phonewaveSource} $out/phonewave
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies, as for
  # Settings.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
in
rustPlatform.buildRustPackage {
  pname = "denial-markup";
  version = "0.1.0-${denialAppsSource.shortRev or "source"}";
  src = source;
  # Markup is a member of denial-apps' root workspace and its lock.
  sourceRoot = "denial-markup-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "markup"
    "-p"
    "redact"
  ];
  # The tests run where the denial-apps work happens (cargo test on the
  # build host); building them again for aarch64 here would double the build.
  doCheck = false;
  # f419ef0a's lock expects newer GPUI, without our touch-pinch patch.
  # Starting with af8c5d3c's Cargo.lock beside the pinned GPUI and Phonewave,
  # run cargo tree -p markup -p redact -p denial-photo-search on the new tree.
  # Drop this lock when the touch fork catches up with Nutus.
  cargoLock = {
    lockFile = ./markup.Cargo.lock;
    # GPUI's git dependencies, each at the commit the lock names.
    allowBuiltinFetchGit = true;
  };
  nativeBuildInputs = [
    pkg-config
    makeWrapper
  ];
  buildInputs = [
    fontconfig
    freetype
    libxkbcommon
    wayland
  ];
  postInstall = ''
    assets=apps/markup
    install -Dm644 "$assets/org.denialwm.Markup.desktop" "$out/share/applications/org.denialwm.Markup.desktop"
    substituteInPlace "$out/share/applications/org.denialwm.Markup.desktop" \
      --replace-fail 'Exec=denial-markup %f' "Exec=$out/bin/denial-markup %f"
    install -Dm644 "$assets/org.denialwm.Markup.png" "$out/share/icons/hicolor/512x512/apps/org.denialwm.Markup.png"
    install -Dm644 LICENSE.md "$out/share/licenses/denial-markup/LICENSE.md"
  '';
  # GPUI opens these libraries dynamically. Copy goes to the clipboard
  # through wl-copy, which Markup looks up on PATH.
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} "$out/bin/denial-markup"
    wrapProgram "$out/bin/denial-markup" --prefix PATH : ${lib.makeBinPath [ wl-clipboard ]}
  '';
  # Every library the program names for dlopen is on its RUNPATH; the
  # wrapper finds wl-copy; a bad option stops before any window opens.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/bin/.denial-markup-wrapped
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    grep -qF ${wl-clipboard}/bin "$out/bin/denial-markup"
    test -x ${wl-clipboard}/bin/wl-copy
    # Both tools must take the foreground lease while the photo watcher runs.
    for reader in "$program" "$out/bin/denial-redact"; do
      grep -qaF denial-npu-foreground "$reader"
    done
    grep -qxF "Exec=$out/bin/denial-markup %f" "$out/share/applications/org.denialwm.Markup.desktop"
    status=0
    "$out/bin/denial-markup" --no-such-option 2>usage || status=$?
    test "$status" = 2
    grep -qF 'usage: denial-markup' usage
    status=0
    "$out/bin/denial-redact" --no-such-option 2>usage || status=$?
    test "$status" = 2
    grep -qF 'usage: denial-redact' usage
    runHook postInstallCheck
  '';
  passthru = { inherit wl-clipboard gpuiSource; };
  meta = {
    description = "Denial's screenshot markup editor and denial-redact, its private-details check";
    homepage = "https://github.com/denialwm/denial-apps";
    license = lib.licenses.gpl3Plus;
    # Two programs: denial-markup (the editor) and denial-redact (the
    # command-line check the preview card runs).
    mainProgram = "denial-markup";
    platforms = [ "aarch64-linux" ];
  };
}
