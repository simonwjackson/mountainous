# Vector5, denial-apps' web browser: its own window (GPUI, Rust,
# vector5-program.nix) over Mozilla's Firefox, which it starts itself from
# firefox/ beside the program. Upstream's packaging/install lays out the
# files, desktop entry and icon included; this patches them for NixOS.
#
# The Firefox is the release that apps/vector5/firefox/RELEASE names, and
# upstream moves that file once its window works with a new one. So it is
# fetched by that file and is not a flake input, unlike other outside
# sources: a second pin could disagree with the first.
#
# The libraries follow nixpkgs' firefox-bin and its wrapper, but on the
# RUNPATH of each of Firefox's files, not in LD_LIBRARY_PATH: that would
# reach the programs that Vector5 and Firefox start. It has to be each file:
# libxul.so opens libEGL, libgbm, libva, FFmpeg and the like while it runs,
# and the loader then reads the RUNPATH of libxul.so, not of the program.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  patchelfUnstable,
  wrapGAppsHook3,
  python3,
  writeShellScriptBin,
  desktop-file-utils,
  gtk3,
  gsettings-desktop-schemas,
  adwaita-icon-theme,
  alsa-lib,
  dbus-glib,
  libxtst,
  curl,
  pciutils,
  libva,
  pipewire,
  udev,
  libgbm,
  libdrm,
  libnotify,
  vulkan-loader,
  ffmpeg_9,
  libglvnd,
  libpulseaudio,
  libxkbcommon,
  wayland,
  xdg-utils,
  denialAppsSource,
  gpuiSource,
  phonewaveSource,
  cross,
}:
let
  program = cross.call ./vector5-program.nix {
    inherit denialAppsSource gpuiSource phonewaveSource;
  };
  arch = stdenv.hostPlatform.parsed.cpu.name;
  release = lib.splitString "\n" (
    builtins.readFile "${denialAppsSource}/apps/vector5/firefox/RELEASE"
  );
  field =
    name: lib.removePrefix "${name}=" (lib.findFirst (lib.hasPrefix "${name}=") (throw "vector5: firefox/RELEASE has no ${name}") release);
  firefoxVersion = field "version";
in
stdenv.mkDerivation (finalAttrs: {
  pname = "vector5";
  inherit (program) version;
  src = fetchurl {
    url = "https://archive.mozilla.org/pub/firefox/releases/${firefoxVersion}/linux-${arch}/en-US/firefox-${firefoxVersion}.tar.xz";
    sha256 = field "sha256_${arch}";
  };
  nativeBuildInputs = [
    autoPatchelfHook
    patchelfUnstable
    wrapGAppsHook3
    python3
  ];
  buildInputs = [
    gtk3
    gsettings-desktop-schemas
    adwaita-icon-theme
    alsa-lib
    dbus-glib
    libxtst
  ];
  appendRunpaths = map (package: "${lib.getLib package}/lib") [
    curl
    pciutils
    libva
    udev
    libgbm
    libnotify
    vulkan-loader
    ffmpeg_9
    libglvnd
    libpulseaudio
    alsa-lib
    libxkbcommon
    wayland
    libdrm
    pipewire
  ];
  # Firefox uses "relrhack" to process relocations from a fixed offset.
  patchelfFlags = [ "--no-clobber-old-sections" ];
  # Mozilla's files are finished, and the program has its RUNPATH already:
  # shrinking it would drop what the program opens with dlopen.
  dontStrip = true;
  dontPatchELF = true;
  dontAutoPatchelf = true;
  dontWrapGApps = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p upstream/apps
    cp -r ${denialAppsSource}/apps/vector5 upstream/apps/vector5
    cp ${denialAppsSource}/LICENSE.md upstream/
    chmod -R u+w upstream
    patchShebangs --build upstream/apps/vector5/firefox upstream/apps/vector5/packaging
    mkdir release root
    find . -mindepth 1 -maxdepth 1 ! -name upstream ! -name release ! -name root -exec mv -t release {} +
    upstream/apps/vector5/packaging/install "$PWD/root" ${program}/bin/vector5 "$PWD/release" ${arch}
    mv root/usr $out
    substituteInPlace $out/share/applications/org.denialwm.Vector5.desktop \
      --replace-fail 'Exec=/usr/lib/vector5/vector5' "Exec=$out/bin/vector5"
    substituteInPlace $out/share/licenses/vector5/FIREFOX \
      --replace-fail /usr/lib/vector5/firefox "$out/lib/vector5/firefox"
    runHook postInstall
  '';
  # The program finds Firefox beside its own file, so the wrapper stays in
  # that folder. xdg-mime is what Settings > default browser runs.
  postFixup = ''
    autoPatchelf $out/lib/vector5/firefox
    wrapProgram $out/lib/vector5/vector5 "''${gappsWrapperArgs[@]}" \
      --suffix PATH : ${lib.makeBinPath [ xdg-utils ]}
    mkdir -p $out/bin
    ln -s ../lib/vector5/vector5 $out/bin/vector5
  '';
  doInstallCheck = true;
  nativeInstallCheckInputs = [ desktop-file-utils ];
  # firefox/check is upstream's own: it starts the patched Firefox without a
  # screen and has Vector5's window in it open, search and question a page.
  # Only on x86_64 (checks.vector5-firefox). A device's build runs in emulation,
  # where Firefox hangs before our window is there, 0.7.12's too, also with a
  # limit of 1500 s (2027-01-01). On a device, run firefoxCheck below.
  installCheckPhase = ''
    runHook preInstallCheck
    entry=$out/share/applications/org.denialwm.Vector5.desktop
    desktop-file-validate "$entry"
    grep -qxF "Exec=$out/bin/vector5 %u" "$entry"
    grep -qxF Icon=org.denialwm.Vector5 "$entry"
    ! grep -qE '/home/|/usr/' "$entry"
    test -s $out/share/icons/hicolor/512x512/apps/org.denialwm.Vector5.png
    test -x $out/lib/vector5/firefox/firefox
    # Every library that libxul.so opens while it runs is found from it.
    libxul=$out/lib/vector5/firefox/libxul.so
    rpath=$(patchelf --print-rpath $libxul)
    for library in libEGL.so.1 libGLESv2.so.2 libgbm.so.1 libdrm.so.2 libva.so.2 libva-drm.so.2 \
      libvulkan.so.1 libpipewire-0.3.so.0 libpulse.so.0 libasound.so.2 libudev.so.1 libnotify.so.4 \
      "libavcodec.so.6[0-3]"; do
      found=
      for dir in ''${rpath//:/ }; do
        for file in $dir/$library; do [ -e "$file" ] && found=1; done
      done
      [ -n "$found" ] || { echo "libxul.so opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    ${lib.optionalString stdenv.hostPlatform.isx86_64 ''
      HOME=$(mktemp -d) timeout 300 upstream/apps/vector5/firefox/check $out/lib/vector5/firefox
    ''}
    runHook postInstallCheck
  '';
  passthru = {
    inherit program firefoxVersion;
    # The same check for the device itself, before a new version counts as good.
    firefoxCheck = writeShellScriptBin "vector5-firefox-check" ''
      export HOME=$(mktemp -d)
      trap 'rm -rf "$HOME"' EXIT
      timeout 300 ${python3}/bin/python3 ${denialAppsSource}/apps/vector5/firefox/check \
        ${finalAttrs.finalPackage}/lib/vector5/firefox && echo "vector5-firefox-check: passed"
    '';
  };
  meta = {
    description = "Denial's web browser, on Firefox's engine (beta)";
    homepage = "https://github.com/denialwm/denial-apps/tree/main/apps/vector5";
    license = [
      lib.licenses.gpl3Plus
      lib.licenses.mpl20
    ];
    mainProgram = "vector5";
    platforms = [
      "aarch64-linux"
      "x86_64-linux"
    ];
  };
})
