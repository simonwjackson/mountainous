# The program of Vector5 (vector5.nix), built as Calls is (calls.nix):
# denial-apps, gpui and phonewave side by side, for aarch64.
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
  # Camera's braun crate: the root workspace names it by path, so Cargo
  # needs it to resolve, though Vector5 does not use it.
  phonewaveSource,
}:
let
  source = runCommand "vector5-source" { } ''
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
  manifest = lib.importTOML "${denialAppsSource}/apps/vector5/Cargo.toml";
in
rustPlatform.buildRustPackage {
  pname = "vector5-program";
  version = "${manifest.package.version}-${denialAppsSource.shortRev or "source"}";
  src = source;
  sourceRoot = "vector5-source/denial-apps";
  cargoBuildFlags = [
    "-p"
    "vector5"
  ];
  # The tests run where the denial-apps work happens.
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
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath dlopened} "$out/bin/vector5"
  '';
}
