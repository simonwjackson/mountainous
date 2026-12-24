# Denial's Polkit agent and its dialogs (GPUI, Rust): the authentication
# prompt, denial-portal's Access request, its app chooser and its file
# chooser (`--file-chooser`, the nutus fork's local/file-chooser). Built
# from denial-apps and gpui as settings.nix builds Settings, in the same
# Cargo workspace, for aarch64; package.nix links it over the Arch
# release's lib/denial-apps/polkit.
#
# Denial knows its own dialogs by the program's file name, `polkit`
# (compositor own_dialogs.rs): the program keeps that name here.
{
  lib,
  rustPlatform,
  runCommand,
  pkg-config,
  fontconfig,
  glib,
  libxkbcommon,
  polkit,
  pam,
  libglvnd,
  vulkan-loader,
  wayland,
  denialAppsSource,
  gpuiSource,
}:
let
  # denial-apps finds gpui beside itself.
  source = runCommand "denial-polkit-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies, as for
  # Settings.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
    # The keyring card verifies the account password via dlopen.
    pam
  ];
in
rustPlatform.buildRustPackage {
  pname = "denial-polkit-agent";
  version = denialAppsSource.shortRev or "source";
  src = source;
  sourceRoot = "denial-polkit-source/denial-apps/apps/settings";
  cargoBuildFlags = [
    "-p"
    "polkit"
  ];
  # The tests run where the denial-apps work happens (cargo test on aka).
  doCheck = false;
  CARGO_TARGET_DIR = "target";
  cargoLock = {
    lockFile = "${denialAppsSource}/apps/settings/Cargo.lock";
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
  # On a landscape screen the file chooser asked for a height of 0, which ends the
  # connection to Denial, and never showed.
  prePatch = ''
    chmod -R u+w ../polkit
    patch -d ../.. -p1 < ${./patches/polkit-files-landscape.patch}
  '';
  postInstall = ''
    install -d $out/lib/denial-apps
    mv $out/bin/polkit $out/lib/denial-apps/polkit
    ln --symbolic ../lib/denial-apps/polkit $out/bin/denial-polkit-agent
  '';
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} $out/lib/denial-apps/polkit
  '';
  # Every library the program names for dlopen is on its RUNPATH, and it
  # knows the file chooser.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/lib/denial-apps/polkit
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0 libpam.so.0; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    # Read whole first: grep -q stops at its first match, and the program
    # then fails writing the rest of its help to a closed pipe.
    "$program" --help >help.txt
    grep -qF -- --file-chooser help.txt
    # Denial Files, which denial-portal --denial-files starts.
    grep -qF -- --denial-files help.txt
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial's Polkit agent and its dialogs";
    homepage = "https://github.com/denialwm/denial-apps";
    license = lib.licenses.gpl3Plus;
    mainProgram = "denial-polkit-agent";
    platforms = [ "aarch64-linux" ];
  };
}
