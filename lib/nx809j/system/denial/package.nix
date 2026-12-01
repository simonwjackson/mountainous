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
  stdenvNoCC,
  # The three archives: denial, denial-flutter-engine, denial-plugin-manager.
  archives,
  autoPatchelfHook,
  zstd,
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
}:
let
  version = "0.6.12";
in
stdenvNoCC.mkDerivation {
  pname = "denial";
  inherit version;
  srcs = archives;
  nativeBuildInputs = [
    autoPatchelfHook
    zstd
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
  # libpulse (media and volume controls).
  runtimeDependencies = [
    libglvnd
    vulkan-loader
    pam
    libpulseaudio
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
  meta = {
    description = "Denial Wayland compositor and Flutter shell (upstream aarch64 binaries)";
    homepage = "https://github.com/denialwm/denial";
    platforms = [ "aarch64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
