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
# RUNPATH of each file, since no wrapper of ours starts Firefox.
{
  lib,
  stdenv,
  fetchurl,
  callPackage,
  autoPatchelfHook,
  patchelfUnstable,
  wrapGAppsHook3,
  python3,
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
}:
let
  program = callPackage ./vector5-program.nix {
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
stdenv.mkDerivation {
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
  runtimeDependencies = [
    curl
    pciutils
    libva.out
    udev
    libgbm
    libnotify
    vulkan-loader
    ffmpeg_9.lib
    libglvnd
    libpulseaudio
    alsa-lib
    libxkbcommon
    wayland
  ];
  appendRunpaths = [ "${pipewire}/lib" ];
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
  installCheckPhase = ''
    runHook preInstallCheck
    entry=$out/share/applications/org.denialwm.Vector5.desktop
    desktop-file-validate "$entry"
    grep -qxF "Exec=$out/bin/vector5 %u" "$entry"
    grep -qxF Icon=org.denialwm.Vector5 "$entry"
    ! grep -qE '/home/|/usr/' "$entry"
    test -s $out/share/icons/hicolor/512x512/apps/org.denialwm.Vector5.png
    test -x $out/lib/vector5/firefox/firefox
    HOME=$(mktemp -d) timeout 300 upstream/apps/vector5/firefox/check $out/lib/vector5/firefox
    runHook postInstallCheck
  '';
  passthru = {
    inherit program firefoxVersion;
  };
  meta = {
    description = "Denial's web browser, on Firefox's engine (beta)";
    homepage = "https://github.com/denialwm/denial-apps/tree/main/apps/vector5";
    license = [
      lib.licenses.gpl3Plus
      lib.licenses.mpl20
    ];
    mainProgram = "vector5";
    platforms = [ "aarch64-linux" ];
  };
}
