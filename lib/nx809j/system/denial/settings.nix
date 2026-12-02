# Denial's Settings app (GPUI, Rust) from denial-apps and gpui-touch, for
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
  denialAppsSource,
  gpuiTouchSource,
}:
let
  # denial-apps finds gpui-touch beside itself.
  source = runCommand "denial-settings-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiTouchSource} $out/gpui-touch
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
rustPlatform.buildRustPackage {
  pname = "denial-settings";
  version = denialAppsSource.shortRev or "source";
  src = source;
  # Settings is a Cargo workspace of its own in denial-apps, with its own
  # lock; the Polkit agent and the plugin manager are its other members.
  sourceRoot = "denial-settings-source/denial-apps/apps/settings";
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
  cargoLock = {
    lockFile = "${denialAppsSource}/apps/settings/Cargo.lock";
    # GPUI's git dependencies, each at the commit the lock names.
    allowBuiltinFetchGit = true;
  };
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
