# Messages (GPUI, Rust), denial-apps' SMS app: it reads and sends the texts
# that dmail keeps (org.dmail.Messages1 on the system bus; simon is in the
# dmail group). Whomever reads and marks the same store, so what is read or
# deleted here is so there too. Calls' Message button starts `messages` from
# the PATH. Built as Calls (calls.nix), for aarch64.
#
# Its second program, messages-notifier, is left out: Whomever notifies of
# each text already, and there would be two.
{
  lib,
  rustPlatform,
  runCommand,
  pkg-config,
  fontconfig,
  freetype,
  libglvnd,
  libxkbcommon,
  vulkan-loader,
  wayland,
  denialAppsSource,
  gpuiSource,
  # The root workspace names Camera's braun crate by path.
  phonewaveSource,
}:
let
  source = runCommand "denial-messages-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
    cp -R ${phonewaveSource} $out/phonewave
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
in
# A source without this would mark a text read in Whomever while Messages is
# in the background or the phone is locked.
assert lib.assertMsg (builtins.pathExists "${denialAppsSource}/apps/messages/src/messages/seen.rs")
  "denial-messages: this denial-apps lacks local/messages-read-when-seen";
rustPlatform.buildRustPackage {
  pname = "denial-messages";
  version = "0.1.0-${denialAppsSource.shortRev or "source"}";
  src = source;
  sourceRoot = "denial-messages-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "messages"
    "--bin"
    "messages"
  ];
  # The tests run where the denial-apps work happens (cargo test on aka).
  doCheck = false;
  cargoLock = {
    lockFile = "${denialAppsSource}/Cargo.lock";
    allowBuiltinFetchGit = true;
  };
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    fontconfig
    freetype
    libxkbcommon
    wayland
  ];
  postInstall = ''
    install -Dm644 apps/messages/org.denialwm.Messages.desktop -t $out/share/applications
    substituteInPlace $out/share/applications/org.denialwm.Messages.desktop \
      --replace-fail 'Exec=/home/logix/.local/bin/messages' "Exec=$out/bin/messages"
    install -Dm644 apps/messages/org.denialwm.Messages.png -t $out/share/icons/hicolor/512x512/apps
    install -Dm644 LICENSE.md -t $out/share/licenses/denial-messages
  '';
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} $out/bin/messages
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/bin/messages
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    grep -qaF org.dmail.Messages1 "$program"
    grep -qxF "Exec=$out/bin/messages" $out/share/applications/org.denialwm.Messages.desktop
    [ "$(ls $out/bin)" = messages ]
    test -s $out/share/icons/hicolor/512x512/apps/org.denialwm.Messages.png
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial's SMS app";
    homepage = "https://github.com/denialwm/denial-apps/tree/main/apps/messages";
    license = lib.licenses.gpl3Plus;
    mainProgram = "messages";
    platforms = [ "aarch64-linux" ];
  };
}
