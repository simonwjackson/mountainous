# Denial's Settings app (GPUI, Rust) from denial-apps and gpui, for
# aarch64. Modeled on upstream's nix/settings.nix, which builds x86_64 only;
# this builds the settings package alone, as the Arch package's
# lib/denial-apps/settings, which package.nix replaces with it.
{
  lib,
  rustPlatform,
  runCommand,
  pkg-config,
  fontconfig,
  glib,
  libxkbcommon,
  polkit,
  libglvnd,
  vulkan-loader,
  wayland,
  # The Denial tree whose settings/SOURCE_LOCK.json names the two commits.
  denialSource,
  denialAppsSource,
  keyringApps ? null,
  gpuiSource,
  # What the lock names. gpuiSource is that plus fixes (gpui.nix).
  lockedGpuiSource,
}:
let
  # Check both base pins, though asama overlays its own Settings and GPUI
  # gets fixes. checks.asama-denial-gpui keeps those to the fixes' files.
  apps = if keyringApps != null then keyringApps else denialAppsSource;
  sourceLock = lib.importJSON "${denialSource}/settings/SOURCE_LOCK.json";
  pinned =
    name: input: locked:
    lib.assertMsg ((input.rev or null) == locked.revision) ''
      ${name} is ${input.rev or "an input without a revision"}, but the Denial
      source's settings/SOURCE_LOCK.json names ${locked.revision} (${locked.repository}).
      Point the ${name} flake input at that commit, or move the lock in the
      Denial source.
    '';
  # denial-apps finds gpui beside itself.
  source = runCommand "denial-settings-source" { } ''
    mkdir $out
    cp -R ${apps} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies. libglvnd
  # (libEGL) is not in upstream's list; the Arch copy this replaces has it
  # on its RUNPATH (package.nix runtimeDependencies), so this keeps it.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
  runtimeLibraryPath = lib.makeLibraryPath dlopened;
in
assert pinned "denial-apps-source" denialAppsSource sourceLock.denial_apps;
assert pinned "gpui-source" lockedGpuiSource sourceLock.gpui;
rustPlatform.buildRustPackage {
  pname = "denial-settings";
  version = apps.shortRev or "source";
  src = source;
  # Settings is a Cargo workspace of its own in denial-apps, with its own
  # lock; the Polkit agent and the plugin manager are its other members.
  sourceRoot = "denial-settings-source/denial-apps/apps/settings";
  buildFeatures = lib.optional (keyringApps != null) "ai-providers";
  cargoBuildFlags = [
    "-p"
    "settings"
  ];
  # The tests run where the denial-apps work happens (cargo test on x86_64);
  # building them again for aarch64 here would double the build.
  doCheck = false;
  # The workspace's own Cargo configuration builds into the denial-apps
  # checkout's shared target, outside the part of the source made writable.
  CARGO_TARGET_DIR = "target";
  # Crates are fetched by Nixpkgs (fetchurl, and builtins.fetchGit for the
  # git ones) at the versions and hashes in denial-apps' Cargo.lock. The same
  # exception to AGENTS.md's flake-input rule as shell.nix's Pub packages:
  # they move with the denial-apps-source input.
  cargoLock = {
    lockFile = "${apps}/apps/settings/Cargo.lock";
    # GPUI's git dependencies, each at the commit the lock names.
    allowBuiltinFetchGit = true;
  };
  # Settings lists and tries Denial's tones with denial-sounds, which it seeks
  # only in /usr/bin (apps/settings/src/tones.rs). Here it is the one that
  # device.nix installs. This goes when the pinned source looks in the PATH
  # (nutus local/settings-finds-sounds).
  postPatch = ''
    if grep -qF '"/usr/bin/denial-sounds"' src/tones.rs; then
      substituteInPlace src/tones.rs \
        --replace-fail /usr/bin/denial-sounds /run/current-system/sw/bin/denial-sounds
    fi
  '';
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    fontconfig
    glib
    libxkbcommon
    polkit
    wayland
  ];
  postInstall = ''
    install -d $out/lib/denial-apps
    mv $out/bin/settings $out/lib/denial-apps/settings
    ln --symbolic ../lib/denial-apps/settings $out/bin/denial-settings
  '';
  postFixup = ''
    patchelf --add-rpath ${runtimeLibraryPath} $out/lib/denial-apps/settings
  '';
  # Every library the program names for dlopen is on its RUNPATH.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/lib/denial-apps/settings
    ${lib.optionalString (keyringApps != null) ''
      # The page title also appears in the feature-off fallback.
      grep -aqF 'Add provider' "$program"
      grep -aqF 'Test connection' "$program"
      grep -aqF 'Create keyring' "$program"
      if grep -aqF 'AI providers are not built into this Settings' "$program"; then
        echo 'Settings shipped the feature-off AI providers page' >&2
        exit 1
      fi
    ''}
    # A source with the data usage notifier ships it beside Settings.
    if [ -e ${apps}/apps/settings/src/bin/data-usage-notifier.rs ]; then
      test -x $out/bin/data-usage-notifier
    fi
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial's Settings app";
    homepage = "https://github.com/denialwm/denial-apps";
    license = lib.licenses.gpl3Plus;
    mainProgram = "denial-settings";
    platforms = [ "aarch64-linux" ];
  };
}
