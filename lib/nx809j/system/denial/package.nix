# Denial 0.6.12, upstream's signed aarch64 Pacman packages
# (packages.denialwm.org/arch/aarch64), unpacked and patched for NixOS.
# Upstream's flake builds x86_64 only; these archives carry the arm64
# Flutter engine. Signatures and hashes were checked on 2026-12-01
# (nx809j-denial-vm spikes/denial-tsurugi, evidence/signatures.log).
#
# The archives are flake inputs (denial-arch-*). The server keeps only
# recent releases: to move, point the three inputs at the new version from
# the repository listing and check the .sig files first.
{
  lib,
  callPackage,
  denialSource ? null,
  stdenvNoCC,
  # The three archives: denial, denial-flutter-engine, denial-plugin-manager.
  archives,
  autoPatchelfHook,
  zstd,
  jq,
  stdenv,
  bash,
  libgbm,
  seatd,
  systemd,
  libinput,
  libxkbcommon,
  fontconfig,
  polkit,
  glib,
  gtk3,
  pango,
  atk,
  cairo,
  libglvnd,
  vulkan-loader,
  pam,
  libpulseaudio,
  wayland,
}:
let
  version = "0.6.12";
  compositor =
    if denialSource == null then
      null
    else
      callPackage ./compositor.nix { inherit denialSource version; };
in
stdenvNoCC.mkDerivation {
  pname = "denial";
  inherit version;
  srcs = archives;
  passthru = lib.optionalAttrs (compositor != null) { inherit compositor; };
  nativeBuildInputs = [
    autoPatchelfHook
    zstd
  ]
  ++ lib.optional (compositor != null) jq;
  # bash: patchShebangs for bin/denial-session.
  buildInputs = [
    bash
    stdenv.cc.cc.lib
    libgbm
    seatd
    systemd
    libinput
    libxkbcommon
    fontconfig
    polkit
    glib
    gtk3
    pango
    atk
    cairo
  ];
  # dlopen()ed: EGL/GL, Vulkan, PAM (the lock screen's password check),
  # libpulse (media and volume controls), and libwayland-client/-egl: the
  # Settings app and the polkit agent are GPUI (Rust) programs that open
  # Wayland at run time and panic without it ("The wayland library could not
  # be loaded").
  runtimeDependencies = [
    libglvnd
    vulkan-loader
    pam
    libpulseaudio
    wayland
  ];
  dontUnpack = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    mkdir unpacked
    for archive in $srcs; do
      tar --zstd --force-local -xf "$archive" -C unpacked
    done
    mkdir -p "$out"
    cp -a unpacked/usr/. "$out/"
    ${lib.optionalString (compositor != null) ''
      install -m755 ${compositor}/bin/deniald "$out/bin/deniald"
    ''}
    # denial-session resolves its package from its own path and reads
    # $out/etc/denial/{session,outputs}.conf when /etc has none.
    cp -a unpacked/etc "$out/etc"
    rm -rf "$out/lib/elogind" "$out/lib/systemd/system-sleep"
    substituteInPlace "$out"/lib/systemd/user/*.service \
      "$out"/share/dbus-1/services/org.freedesktop.impl.portal.desktop.denial.service \
      --replace-fail /usr/bin "$out/bin"
    # Arch keeps the Settings app at /usr/lib/denial-apps/settings; the
    # package's own copy is bin/denial-settings.
    substituteInPlace "$out"/share/applications/org.denialwm.Settings.desktop \
      "$out"/share/applications/org.denialwm.Welcome.desktop \
      --replace-fail /usr/lib/denial-apps/settings "$out/bin/denial-settings"
    runHook postInstall
  '';
  # autoPatchelf sees only DT_NEEDED. Each library below is dlopen()ed by
  # name; a program that names one must find it on its RUNPATH.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    ${lib.optionalString (compositor != null) ''
      version=$(cat "$out/share/denial/version")
      test "$version" = ${lib.escapeShellArg version}
      metadata="$out/share/denial/flutter-engine"
      cmp "$metadata/SOURCE_LOCK.json" ${denialSource}/prebuilt/flutter-engine/SOURCE_LOCK.json
      abi=$(jq -er '.compatibility.flutter_engine_abi' "$metadata/manifest.json")
      kit="$out/lib/denial/plugin-build-kit/kit.json"
      test "$(jq -er '.identity.flutter_generation' "$kit")" = "$abi"
      test "$(jq -er '.identity.source_revision' "$kit")" = ${lib.escapeShellArg denialSource.rev}
      test "$(jq -er '.identity.engine_source_lock_sha256' "$kit")" = "$(sha256sum "$metadata/SOURCE_LOCK.json" | cut -d ' ' -f 1)"
      "$out/bin/deniald" --version | grep -xF "deniald $version (build $version; Flutter Engine ABI $abi)"
    ''}
    status=0
    for f in "$out"/bin/* "$out"/lib/denial-apps/*; do
      [ -L "$f" ] && continue
      isELF "$f" || continue
      rpath=$(patchelf --print-rpath "$f")
      for lib in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libpam.so.0 libpulse.so.0; do
        grep -qaF "$lib" "$f" || continue
        found=
        for dir in ''${rpath//:/ }; do
          [ -e "$dir/$lib" ] && found=1 && break
        done
        [ -n "$found" ] || { echo "$f opens $lib, not on its RUNPATH" >&2; status=1; }
      done
    done
    [ "$status" = 0 ]
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial Wayland compositor and Flutter shell (upstream aarch64 binaries)";
    homepage = "https://github.com/denialwm/denial";
    platforms = [ "aarch64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
