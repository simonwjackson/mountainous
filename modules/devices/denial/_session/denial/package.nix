# Denial 0.7.15, upstream's signed aarch64 Pacman packages
# (packages.denialwm.org/arch/aarch64), unpacked and patched for NixOS.
# Upstream's flake builds x86_64 only; these archives carry the arm64
# Flutter engine. On 2026-12-31 each .sig was checked with gpg against the
# source tree's packaging/arch/denial-repo-key.asc: a good signature of
# AE4108FA5E91E26BE0EE331E0F5B3AD16E023091's. Each flake input's file is the
# checked archive (SHA-256):
#   denial                6d3e94bcffc4790366820bf2b99177d6abdbbcb5bfcbdee3a66e8d039b656c36
#   denial-flutter-engine 93b764f9ca307916e6c0ad5eba84b18434af105e3f75f241c6e9b5278a824348
#   denial-plugin-manager 1c52d26bcae36479ba43f62f583c0ac7673752992385c4650534c25d05e5e46d
# Flutter stays 3.50.3 (flutter_generation 3.50.3.denial1, Dart 3.14.3), and
# the kit names 1d77c018, which is v0.7.15. Its engine is a newer build
# (Flutter fork d427f684).
#
# The archives are flake inputs (denial-arch-*). The server keeps only
# recent releases: to move, point the three inputs at the new version from
# the repository listing and check the .sig files first.
#
# With denialSource, deniald (compositor.nix), denial-portal (portal.nix)
# and the Flutter shell (shell.nix) are built from that tree; with
# denialAppsSource and gpuiSource, so is the Settings app (settings.nix);
# with polkitSource and gpuiSource, the Polkit agent and its dialogs
# (polkit.nix), which the portal starts. The engine, its ICU
# data and the plugin build kit stay the Arch release's: the shell is
# compiled with that kit, so it matches that engine.
{
  lib,
  callPackage,
  cross,
  denialSource ? null,
  # For the shell: the denial-plugin-manager archive (it carries the plugin
  # build kit), the denial-plugins commit dart_shell/pubspec.lock names, and
  # the Dart SDK zip the kit names.
  pluginManagerArchive ? null,
  taskbarSource ? null,
  dartSdk ? null,
  # Plugins compiled into the shell (shell.nix).
  localPlugins ? [ ],
  denialAppsSource ? null,
  keyringApps ? null,
  gpuiSource ? null,
  # The GPUI that denialSource's settings lock names (gpui.nix).
  lockedGpuiSource ? null,
  # Wraps each denial-apps package (Settings, the Polkit agent) with its
  # source: Simon's theme into denial-look's slot (acceptance.nix's apps).
  themeApps ? (src: drv: drv),
  # The denial-apps tree the Polkit agent is built from.
  polkitSource ? null,
  stdenvNoCC,
  makeWrapper,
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
  # The Arch release, in one place: bump version and releaseRevision together
  # with the three denial-arch-* inputs. releaseRevision is the commit those
  # packages were built from (their kit.json identity). shell-toolchain.nix
  # takes both from here and checks them against the kit.
  version = "0.7.15";
  releaseRevision = "1d77c01830ea1192d3a581d9fec9f9ca40331ce4";
  compositor =
    if denialSource == null then
      null
    else
      cross.call ./compositor.nix { inherit denialSource version; };
  shell =
    if denialSource == null then
      null
    else
      cross.callPackage ./shell.nix {
        inherit denialSource taskbarSource localPlugins;
        toolchain = cross.shellToolchain (callPackage ./shell-toolchain.nix {
          inherit
            pluginManagerArchive
            dartSdk
            version
            releaseRevision
            ;
        });
      };
  endsWithConnection = import ./gpui-connection-end.nix;
  settingsSource = if keyringApps != null then keyringApps else denialAppsSource;
  settings =
    if denialAppsSource == null then
      null
    else
      endsWithConnection (
        themeApps settingsSource (
          callPackage ./settings.nix {
            inherit
              denialSource
              denialAppsSource
              gpuiSource
              lockedGpuiSource
              keyringApps
              ;
          }
        )
      );
  portal =
    if denialSource == null then null else cross.call ./portal.nix { inherit denialSource version; };
  polkitAgent =
    if polkitSource == null then
      null
    else
      endsWithConnection (
        themeApps polkitSource (
          cross.call ./polkit.nix {
            denialAppsSource = polkitSource;
            inherit gpuiSource;
          }
        )
      );
in
stdenvNoCC.mkDerivation {
  pname = "denial";
  inherit version;
  srcs = archives;
  passthru =
    lib.optionalAttrs (compositor != null) { inherit compositor shell portal; }
    // lib.optionalAttrs (settings != null) { inherit settings; }
    // lib.optionalAttrs (polkitAgent != null) { inherit polkitAgent; };
  nativeBuildInputs = [
    autoPatchelfHook
    zstd
  ]
  ++ lib.optionals (compositor != null) [
    jq
    makeWrapper
  ];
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
      # deniald loads lib/denial/flutter as one bundle: the Arch engine and
      # ICU data with this shell's snapshot and assets.
      install -m755 ${shell}/lib/libapp.so "$out/lib/denial/flutter/lib/libapp.so"
      rm -r "$out/lib/denial/flutter/data/flutter_assets"
      cp -R ${shell}/data/flutter_assets "$out/lib/denial/flutter/data/flutter_assets"
      # NixOS composes this shell's plugins (shell.nix), and the plugin
      # manager cannot change them here: autoPatchelf rewrote the programs of
      # its build kit, apply would compile on the phone, and deniald turns
      # away its compositions (the marker below). So its command goes, with
      # its metadata and the Dart SDK only it runs. Without the command
      # Settings has no plugin switches, and deniald does not start it at
      # login to build again (docs/asama.md, "Settings > Plugins").
      rm -r "$out/bin/denial-plugins" "$out/bin/denial-plugins.installation.json" \
        "$out/lib/denial/dart-sdk"
      ${lib.optionalString ((denialSource.rev or null) != releaseRevision) ''
        # The shell's source identity. deniald loads a plugin composition
        # only when its sealed identity equals this marker, and the plugin
        # manager compiles compositions from the build kit's runtime, which
        # holds the release's Dart, not this tree's. With the release marker
        # a composition would load and drop this shell's changes; with this
        # one deniald turns it away ("plugin bundle source does not match
        # installed Denial"), the manager refuses an automatic rebuild
        # (rebuild.rs require_matching_kit), and this shell stays.
        jq --arg revision ${lib.escapeShellArg (denialSource.rev or "unknown")} \
          '.source_revision = $revision' \
          "$out/lib/denial/flutter/.denial-ui-source.json" >denial-ui-source.json
        install -m644 denial-ui-source.json "$out/lib/denial/flutter/.denial-ui-source.json"
      ''}
      # The portal from the same tree, starting the dialog program this
      # package holds, as upstream's Nix package does.
      rm "$out/bin/denial-portal"
      makeWrapper ${portal}/bin/denial-portal "$out/bin/denial-portal" \
        --add-flags "--dialog $out/lib/denial-apps/polkit"
      # The interfaces it serves and their routing, as that tree has them:
      # xdg-desktop-portal routes only what denial.portal lists.
      install -m644 ${denialSource}/packaging/arch/denial.portal \
        "$out/share/xdg-desktop-portal/portals/denial.portal"
      install -m644 ${denialSource}/packaging/arch/denial-portals.conf \
        "$out/share/xdg-desktop-portal/denial-portals.conf"
      # The second FileChooser backend, Denial Files (`denial-portal
      # --denial-files`, through the wrapper above), which the tree has
      # since denial's local/file-chooser-provider. The unit's and D-Bus
      # file's /usr/bin is replaced below with the others'.
      install -m644 ${denialSource}/packaging/arch/denial-files.portal \
        "$out/share/xdg-desktop-portal/portals/denial-files.portal"
      install -m644 ${denialSource}/packaging/arch/denial-files-portal.service \
        "$out/lib/systemd/user/denial-files-portal.service"
      install -m644 \
        ${denialSource}/packaging/arch/org.freedesktop.impl.portal.desktop.denial-files.service \
        "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.denial-files.service"
    ''}${lib.optionalString (settings != null) ''
      # A link, as upstream's Nix package does: autoPatchelf leaves it as built.
      ln -sf ${settings}/lib/denial-apps/settings "$out/lib/denial-apps/settings"
    ''}${lib.optionalString (polkitAgent != null) ''
      # The agent and its dialogs; bin/denial-polkit-agent links here.
      ln -sf ${polkitAgent}/lib/denial-apps/polkit "$out/lib/denial-apps/polkit"
    ''}
    # denial-session resolves its package from its own path and reads
    # $out/etc/denial/{session,outputs}.conf when /etc has none.
    cp -a unpacked/etc "$out/etc"
    rm -rf "$out/lib/elogind" "$out/lib/systemd/system-sleep"
    # 0.7.0 added denial-protect@.service, a system unit deniald starts
    # through polkit to exempt itself from the OOM killer; Arch keeps its
    # script under /usr/lib/denial.
    substituteInPlace "$out"/lib/systemd/system/denial-protect@.service \
      --replace-fail /usr/lib/denial "$out/lib/denial"
    substituteInPlace "$out"/lib/systemd/user/*.service \
      "$out"/share/dbus-1/services/org.freedesktop.impl.portal.desktop.denial*.service \
      --replace-fail /usr/bin "$out/bin"
    # How the wlroots portal asks which screen to share; portals.nix gives
    # the devices the same.
    substituteInPlace "$out/etc/xdg/xdg-desktop-portal-wlr/Denial" \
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
      test "$(jq -er '.identity.source_revision' "$kit")" = ${releaseRevision}
      test "$(jq -er '.identity.engine_source_lock_sha256' "$kit")" = "$(sha256sum "$metadata/SOURCE_LOCK.json" | cut -d ' ' -f 1)"
      "$out/bin/deniald" --version | grep -xF "deniald $version (build $version; Flutter Engine ABI $abi)"
      # The shell's snapshot must be the one the Arch engine runs.
      snapshot=$(grep -aoE '[0-9a-f]{32}product ' "$out/lib/denial/flutter/lib/libapp.so" | head -n1 | cut -c1-32)
      test -n "$snapshot"
      grep -qaF "$snapshot" "$out/lib/denial/flutter/lib/libflutter_engine.so"
      test -f "$out/lib/denial/flutter/.denial-ui-source.json"
      if ls "$out"/bin | grep -F denial-plugins; then
        echo "the plugin manager is still here: Settings would show switches that fail" >&2
        exit 1
      fi
      grep -qF -- "--dialog $out/lib/denial-apps/polkit" "$out/bin/denial-portal"
      cmp "$out/share/xdg-desktop-portal/portals/denial.portal" ${denialSource}/packaging/arch/denial.portal
      cmp "$out/share/xdg-desktop-portal/portals/denial-files.portal" ${denialSource}/packaging/arch/denial-files.portal
      grep -qxF "Exec=$out/bin/denial-portal --denial-files" \
        "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.denial-files.service"
      grep -qxF "ExecStart=$out/bin/denial-portal --denial-files" \
        "$out/lib/systemd/user/denial-files-portal.service"
    ''}${lib.optionalString (polkitAgent != null) ''
      test "$(readlink -f "$out/bin/denial-polkit-agent")" = ${polkitAgent}/lib/denial-apps/polkit
    ''}${lib.optionalString (settings != null) ''
      test -x "$out/bin/denial-settings"
      test "$(readlink -f "$out/bin/denial-settings")" = ${settings}/lib/denial-apps/settings
    ''}
    # Every unit and D-Bus service runs from the store, not from /usr.
    if grep -rn /usr/ "$out"/lib/systemd "$out"/share/dbus-1; then
      echo "a unit or D-Bus service still names /usr" >&2
      exit 1
    fi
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
