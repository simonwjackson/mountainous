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
  crossGcc = lib.getLib cross.stdenv.cc.cc;
  nativeGcc = lib.getLib pkgs.stdenv.cc.cc;
  nativeRuntime =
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
            patchelf --set-interpreter ${pkgs.stdenv.cc.bintools.dynamicLinker} "$f"
          fi
          rpath=$(patchelf --print-rpath "$f" 2>/dev/null) || continue
          patchelf --set-rpath "$(sed -E \
            -e 's,${cross.stdenv.cc.libc}/lib,${pkgs.glibc}/lib,g' \
            -e 's,${crossGcc}/(aarch64-unknown-linux-gnu/)?lib,${nativeGcc}/lib,g' <<<"$rpath")" "$f"
        done
      '';
    });
in
{
  inherit callPackage nativeRuntime;
  call = file: args: nativeRuntime (callPackage file args);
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
