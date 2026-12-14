# Droidloom's released aarch64 Pacman packages, with their programs linked
# to Nix's libraries.
#
# Adapted from upstream's package.nix, denialwm/droidloom branch `nixos` at
# 6bb25ee4 (x86_64 only). Droidloom: Copyright (C) 2026 Doctor Logix,
# GPL-3.0-or-later (upstream LICENSE and THIRD_PARTY.md); this file keeps
# that license. SPDX-License-Identifier: GPL-3.0-or-later
#
# Changes from upstream: the archives are flake inputs (droidloom-arch-*),
# not fetchurl, and the build checks each against the SHA-256 in
# ./release.json, which comes from upstream's unsigned aarch64 droidloom.db;
# wayland is a build input (below).
# droidloomd's `/usr/bin/env` becomes coreutils' env: upstream's rewrite of
# /usr/bin/ made it a path that does not exist, so `before-start` never ran.
{
  lib,
  stdenv,
  autoPatchelfHook,
  coreutils,
  libarchive,
  libdrm,
  libgbm,
  libgcc,
  libxkbcommon,
  pipewire,
  systemd,
  vulkan-loader,
  wayland,
  release ? lib.importJSON ./release.json,
  # The four archives (flake inputs): runtime, image, base, gapps.
  archives,
  # Google apps (Play Store and Play services).
  gapps ? false,
}:
let
  # Unpacks only after the archive matches the hash in the package database.
  unpack = name: ''
    echo "${release.${name}.sha256}  ${archives.${name}}" | sha256sum -c --quiet
    bsdtar -xf ${archives.${name}} -C $out --strip-components=1 usr
  '';
  # Changes far less often than the rest, so each version is stored once.
  base = stdenv.mkDerivation {
    pname = "droidloom-base";
    inherit (release.base) version;
    nativeBuildInputs = [ libarchive ];
    dontUnpack = true;
    dontFixup = true;
    installPhase = ''
      mkdir $out
      ${unpack "base"}
    '';
  };
in
stdenv.mkDerivation {
  pname = "droidloom";
  inherit (release.runtime) version;
  nativeBuildInputs = [
    libarchive
    autoPatchelfHook
  ];
  buildInputs = [
    libdrm
    libgbm
    libgcc
    libxkbcommon
    pipewire
    # droidloom-wayland, -devices and -gpu-server link libwayland-server;
    # autoPatchelf does not look in runtimeDependencies.
    wayland
  ];
  # Opened while running.
  runtimeDependencies = [
    vulkan-loader
    wayland
  ];
  dontUnpack = true;
  # Android's programs are finished and are not for this system.
  dontStrip = true;
  dontPatchELF = true;
  dontPatchShebangs = true;
  dontAutoPatchelf = true;
  installPhase = ''
    runHook preInstall
    mkdir $out
    ${lib.concatMapStrings unpack (
      [
        "runtime"
        "image"
      ]
      ++ lib.optional gapps "gapps"
    )}
    rm -r $out/share/libalpm
    ln -s ${base}/lib/droidloom/images/images/*.img $out/lib/droidloom/images/images/
    sed -i "s|/usr/bin/systemctl|${systemd}/bin/systemctl|g; s|/usr/bin/env |${coreutils}/bin/env |g; s|/usr/bin/|$out/bin/|g" \
      $out/lib/systemd/*/*.service
    runHook postInstall
  '';
  postFixup = ''
    autoPatchelf $out/bin $out/lib/droidloom/droidloom-package-helper
  '';
  meta = {
    description = "Android applications in native Wayland windows";
    homepage = "https://github.com/denialwm/droidloom";
    # Upstream's label. The Android images also carry Apache-2.0 and
    # Android's own terms, and the Google apps Google's (droidloom.db).
    license = lib.licenses.gpl3Plus;
    platforms = [ "aarch64-linux" ];
    mainProgram = "droidloomctl";
  };
}
