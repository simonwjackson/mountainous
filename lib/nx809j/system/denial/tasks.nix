# Tasks (GPUI, Rust), the task manager of nutus's local/task-manager and
# local/process-data: `denial-tasks` lists open apps (by window), the
# Android container, background services and the system, with CPU, memory,
# GPU and battery share, and closes them. It reads Denial's `windows.get`
# on the control socket (denial's local/window-info); with an older deniald
# the window facts are hidden. Other users' processes go through
# `denial-procs-helper` under pkexec and the org.denialwm.tasks.* Polkit
# actions. Built from the same denial-apps and gpui commits as Settings and
# Markup, for aarch64.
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
  denialAppsSource,
  gpuiSource,
  # Camera's braun crate: the root workspace names it by path, so Cargo
  # needs it to resolve, though Tasks does not use it.
  phonewaveSource,
}:
let
  # denial-apps finds gpui and phonewave beside itself.
  source = runCommand "denial-tasks-source" { } ''
    mkdir $out
    cp -R ${denialAppsSource} $out/denial-apps
    cp -R ${gpuiSource} $out/gpui
    cp -R ${phonewaveSource} $out/phonewave
  '';
  # Loaded with dlopen rather than recorded as ELF dependencies, as for
  # Settings and Markup.
  dlopened = [
    fontconfig
    libglvnd
    libxkbcommon
    vulkan-loader
    wayland
  ];
in
rustPlatform.buildRustPackage {
  pname = "denial-tasks";
  version = "0.1.0-${denialAppsSource.shortRev or "source"}";
  src = source;
  sourceRoot = "denial-tasks-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "tasks"
    "-p"
    "denial-procs"
    "--bin"
    "denial-tasks"
    "--bin"
    "denial-procs-helper"
  ];
  # The tests run where the denial-apps work happens (cargo test on aka).
  doCheck = false;
  cargoLock = {
    lockFile = "${denialAppsSource}/Cargo.lock";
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
  # The client calls pkexec with this helper path, compiled in; the Polkit
  # policy names the same path.
  preBuild = ''
    export DENIAL_PROCS_HELPER=$out/libexec/denial-procs-helper
  '';
  postInstall = ''
    assets=apps/tasks
    install -Dm755 "$out/bin/denial-procs-helper" "$out/libexec/denial-procs-helper"
    rm "$out/bin/denial-procs-helper"
    install -Dm644 libraries/denial-procs/packaging/org.denialwm.tasks.policy \
      "$out/share/polkit-1/actions/org.denialwm.tasks.policy"
    substituteInPlace "$out/share/polkit-1/actions/org.denialwm.tasks.policy" \
      --replace-fail /usr/lib/denial-apps/denial-procs-helper "$out/libexec/denial-procs-helper"
    install -Dm644 "$assets/org.denialwm.Tasks.desktop" "$out/share/applications/org.denialwm.Tasks.desktop"
    substituteInPlace "$out/share/applications/org.denialwm.Tasks.desktop" \
      --replace-fail 'Exec=denial-tasks' "Exec=$out/bin/denial-tasks"
    install -Dm644 "$assets/org.denialwm.Tasks.png" "$out/share/icons/hicolor/512x512/apps/org.denialwm.Tasks.png"
    install -Dm644 LICENSE.md "$out/share/licenses/denial-tasks/LICENSE.md"
  '';
  # pkexec is a setuid wrapper in /run/wrappers/bin; systemctl stops units.
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} "$out/bin/denial-tasks"
    wrapProgram "$out/bin/denial-tasks" --prefix PATH : /run/wrappers/bin --suffix PATH : /run/current-system/sw/bin
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    program=$out/bin/.denial-tasks-wrapped
    rpath=$(patchelf --print-rpath "$program")
    for library in libwayland-client.so.0 libwayland-egl.so.1 libEGL.so.1 libvulkan.so.1 libxkbcommon.so.0; do
      grep -qaF "$library" "$program" || continue
      found=
      for dir in ''${rpath//:/ }; do
        [ -e "$dir/$library" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$program opens $library, not on its RUNPATH" >&2; exit 1; }
    done
    grep -qaF "$out/libexec/denial-procs-helper" "$program"
    test -x "$out/libexec/denial-procs-helper"
    grep -qF "$out/libexec/denial-procs-helper" "$out/share/polkit-1/actions/org.denialwm.tasks.policy"
    ! grep -qF /usr/lib/denial-apps "$out/share/polkit-1/actions/org.denialwm.tasks.policy"
    grep -qxF "Exec=$out/bin/denial-tasks" "$out/share/applications/org.denialwm.Tasks.desktop"
    runHook postInstallCheck
  '';
  meta = {
    description = "Denial's task manager";
    homepage = "https://github.com/denialwm/denial-apps/issues/11";
    license = lib.licenses.gpl3Plus;
    mainProgram = "denial-tasks";
    platforms = [ "aarch64-linux" ];
  };
}
