# Denial's Rust programs and its shell, compiled on x86_64 for a device's aarch64, so that
# no phone compiles them. `call FILE ARGS` is pkgs.callPackage with an x86_64 toolchain:
# the libraries, and so all that a program names at run time, are PKGS' own aarch64 ones.
# The cross compiler has a glibc and a libgcc_s of its own; every program names the
# device's instead (nativeRuntime), and the build fails when one is left.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  cross =
    (import inputs.nixpkgs { system = "x86_64-linux"; }).pkgsCross.aarch64-multiplatform;
  build = cross.buildPackages;
  tools = {
    inherit (cross) rustPlatform stdenv stdenvNoCC;
    inherit (build)
      pkg-config
      runCommand
      fetchurl
      yq-go
      jq
      which
      patchelf
      ;
    makeWrapper = build.makeWrapper.overrideAttrs { shell = pkgs.runtimeShell; };
    callPackage = callPackage;
  };
  callPackage = lib.callPackageWith (pkgs // tools);
  # PKGS' libraries as finished store paths, without the aarch64 derivations behind them.
  # The fleet's `nix build` takes a plan that holds one for emulation, and gives it two
  # places on one machine. The paths must be in the store that evaluates this.
  finished =
    drv:
    let
      plain =
        name:
        let
          path = builtins.unsafeDiscardStringContext drv.${name}.outPath;
        in
        {
          type = "derivation";
          inherit (drv) name outputs;
          outputName = name;
          outputSpecified = true;
          outPath = builtins.appendContext path { ${path}.path = true; };
        };
      all = lib.genAttrs drv.outputs plain;
    in
    all // plain drv.outputName // all // { outputSpecified = false; };
  libraries = lib.genAttrs [
    "coreutils"
    "dbus"
    "ddcutil"
    "ffmpeg"
    "fontconfig"
    "freetype"
    "glib"
    "libgbm"
    "libglvnd"
    "libinput"
    "libpulseaudio"
    "libxkbcommon"
    "pam"
    "polkit"
    "seatd"
    "sqlite"
    "systemd"
    "vulkan-loader"
    "wayland"
    "wl-clipboard"
  ] (name: finished pkgs.${name});
  bash = finished pkgs.bash;
  glibc = finished pkgs.glibc;
  callFinished = lib.callPackageWith (
    pkgs
    // tools
    // libraries
    // {
      callPackage = callFinished;
      makeWrapper = build.makeWrapper.overrideAttrs { shell = "${bash}/bin/bash"; };
    }
  );
  crossGcc = lib.getLib cross.stdenv.cc.cc;
  nativeGcc = (finished pkgs.stdenv.cc.cc).lib;
  nativeRuntime =
    { glibc, nativeGcc }:
    drv:
    drv.overrideAttrs (old: {
      disallowedReferences = [
        cross.stdenv.cc.libc
        crossGcc
      ];
      postFixup = (old.postFixup or "") + ''
        find $out -type f -print0 | while IFS= read -r -d "" f; do
          isELF "$f" || continue
          if patchelf --print-interpreter "$f" >/dev/null 2>&1; then
            patchelf --set-interpreter ${glibc}/lib/ld-linux-aarch64.so.1 "$f"
          fi
          rpath=$(patchelf --print-rpath "$f" 2>/dev/null) || continue
          patchelf --set-rpath "$(sed -E \
            -e 's,${cross.stdenv.cc.libc}/lib,${glibc}/lib,g' \
            -e 's,${crossGcc}/(aarch64-unknown-linux-gnu/)?lib,${nativeGcc}/lib,g' <<<"$rpath")" "$f"
        done
      '';
    });
in
{
  inherit callPackage;
  # What must be in the store first.
  finished = lib.attrValues libraries ++ [ bash glibc nativeGcc ];
  call = file: args: nativeRuntime { inherit glibc nativeGcc; } (callFinished file args);
  # The same with the libraries' derivations. Clock was built this way first.
  callWithPlans =
    file: args:
    nativeRuntime {
      inherit (pkgs) glibc;
      nativeGcc = lib.getLib pkgs.stdenv.cc.cc;
    } (callPackage file args);
  # shell-toolchain.nix's kit with an x86_64 Dart, of the version and revision its
  # Flutter tool is compiled for. The kit's three own programs are arm64 only: gen_snapshot
  # writes the code of the machine it is built for. They run under qemu.
  shellToolchain =
    native:
    build.runCommand "denial-shell-toolchain-cross-${native.version}"
      {
        nativeBuildInputs = [ build.unzip ];
        dartSdk = build.fetchurl {
          url = "https://storage.googleapis.com/dart-archive/channels/stable/release/3.14.3/sdk/dartsdk-linux-x64-release.zip";
          hash = "sha256-ZI696WKqszQJnctfm7vOfFjnuJo0OuiygpDJcjv6vgI=";
        };
      }
      ''
        mkdir $out
        cp -R ${native}/kit $out/kit
        chmod -R u+w $out/kit
        unzip -q $dartSdk -d $out
        for f in $out/dart-sdk/bin/dart $out/dart-sdk/bin/dartaotruntime $out/dart-sdk/bin/dartvm; do
          [ ! -f $f ] || ${build.patchelf}/bin/patchelf \
            --set-interpreter ${build.stdenv.cc.bintools.dynamicLinker} \
            --set-rpath ${lib.getLib build.stdenv.cc.cc}/lib $f
        done
        for id in version revision; do cmp ${native}/dart-sdk/$id $out/dart-sdk/$id; done
        engine=engine/out/denial_linux_arm64_release
        ln -sfn $out/dart-sdk $out/kit/flutter/bin/cache/dart-sdk
        ln -sfn $out/dart-sdk $out/kit/$engine/dart-sdk
        for program in gen_snapshot impellerc font-subset; do
          rm $out/kit/$engine/$program
          printf '#!%s\nexec %s %s "$@"\n' ${build.runtimeShell} \
            ${build.qemu-user}/bin/qemu-aarch64 ${native}/kit/$engine/$program >$out/kit/$engine/$program
          chmod +x $out/kit/$engine/$program
        done
        $out/dart-sdk/bin/dart --version
        $out/kit/$engine/gen_snapshot --version
      '';
}
