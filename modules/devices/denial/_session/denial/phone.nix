# Phone (GPUI, Rust), denial-apps' app for calls, texts and contacts. It is
# what Calls and Messages were until Denial 0.7.12, in one app with one icon.
#
# - Calls: it dials, answers, holds and ends the modem's call through dmail's
#   org.dmail.Voice1 on the system bus (simon is in the dmail group), and
#   mutes or moves the call to the speaker through callaudio's
#   org.callaudio.CallAudio1 on the session bus. The call log is dmail's.
# - Texts: it reads and sends those that dmail keeps (org.dmail.Messages1).
#   Whomever reads and marks the same store, so what is read or deleted here
#   is so there too.
# - Contacts are the vCards in $XDG_DATA_HOME/contacts.
#
# It keeps Calls' desktop id, org.denialwm.Calls: Denial's default
# lockScreen.callsApp, which calls-manager starts for a ringing call. And it
# keeps the files of both apps in $XDG_STATE_HOME/denial/{calls,messages}:
# favourites, drafts, pins and unread marks.
#
# `calls` and `messages` are links to it, for who starts them by name from the
# PATH: Whomever's call button runs `calls +NUMBER`. Phone goes by the name it
# was started with, so they are links and not wrappers.
#
# Its second program, messages-notifier, is left out: Whomever notifies of
# each text already, and there would be two.
#
# Built with the same GPUI as Settings (gpui.nix), for aarch64.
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
  # The root workspace names Camera's braun crate by path, and Clock's sounds.
  phonewaveSource,
}:
let
  # denial-apps finds gpui and phonewave beside itself.
  source = runCommand "denial-phone-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
    cp -R ${phonewaveSource} $out/phonewave
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies, as for
  # Settings, Markup and Tasks.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
  sourceHas =
    text: file:
    let
      path = "${denialAppsSource}/apps/phone/src/${file}";
    in
    builtins.pathExists path && lib.hasInfix text (builtins.readFile path);
in
# Without this a text would count as read, in Whomever too, while Phone is in
# the background.
assert lib.assertMsg (sourceHas "is_window_active()" "calls.rs")
  "denial-phone: this denial-apps lacks local/messages-read-when-seen, or is from before Phone (0.7.12)";
# dmail says `unsent` and `refused` of a text that did not go out. Without
# this Phone would show it as sent.
assert lib.assertMsg (sourceHas ''"unsent" | "refused"'' "conversations.rs")
  "denial-phone: this denial-apps lacks local/phone-unsent-states";
rustPlatform.buildRustPackage {
  pname = "denial-phone";
  version = "0.1.0-${denialAppsSource.shortRev or "source"}";
  src = source;
  sourceRoot = "denial-phone-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "phone"
    "--bin"
    "phone"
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
  # Upstream's entry runs the developer's ~/.local/bin/phone; the launcher
  # and calls-manager start the store path instead.
  postInstall = ''
    ln --symbolic phone $out/bin/calls
    ln --symbolic phone $out/bin/messages
    install -Dm644 apps/phone/org.denialwm.Calls.desktop -t $out/share/applications
    substituteInPlace $out/share/applications/org.denialwm.Calls.desktop \
      --replace-fail 'Exec=/home/logix/.local/bin/phone' "Exec=$out/bin/phone"
    # The icon, and the dark one the user can pick in Mix.
    install -Dm644 apps/phone/org.denialwm.Calls*.png -t $out/share/icons/hicolor/512x512/apps
    install -Dm644 LICENSE.md -t $out/share/licenses/denial-phone
  '';
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} $out/bin/phone
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/bin/phone
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    for name in org.dmail.Voice1 org.dmail.Messages1 org.denialwm.Calls; do
      grep -qaF "$name" "$program" || { echo "$program does not name $name" >&2; exit 1; }
    done
    # One app: its program under three names, and one entry in the launcher.
    [ "$(ls -x $out/bin | xargs)" = "calls messages phone" ]
    for name in calls messages; do
      [ "$(readlink -f $out/bin/$name)" = "$program" ]
    done
    [ "$(ls $out/share/applications)" = org.denialwm.Calls.desktop ]
    grep -qxF "Exec=$out/bin/phone %f" $out/share/applications/org.denialwm.Calls.desktop
    ! grep -qF /home/ $out/share/applications/org.denialwm.Calls.desktop
    test -s $out/share/icons/hicolor/512x512/apps/org.denialwm.Calls.png
    test -s $out/share/icons/hicolor/512x512/apps/org.denialwm.Calls-dark.png
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial's app for calls, texts and contacts";
    homepage = "https://github.com/denialwm/denial-apps/tree/main/apps/phone";
    license = lib.licenses.gpl3Plus;
    mainProgram = "phone";
    platforms = [ "aarch64-linux" ];
  };
}
