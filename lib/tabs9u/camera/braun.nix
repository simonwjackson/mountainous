# Phonewave's camera service as asama builds it, with what this tablet adds. Cross-built
# on x86_64, then linked to the same C library as the rest of the system.
{ pkgs, buildPkgs, inputs }:
let
  inherit (pkgs) lib;
  package = pkgs': (pkgs'.callPackage "${inputs.nixos-nx809j}/pkgs/phonewave/braun.nix" {
    phonewave = inputs.nx809j-phonewave-camera;
  }).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./braun-same-address.patch ];
    postPatch = (old.postPatch or "") + ''
      cp --no-preserve=mode ${./sensors}/*.toml sensors/
      # The driver in the branch is called hi1337.
      cp sensors/hi1337-gts9u.toml sensors/hi1337.toml
      # braun's own test reads every calibration of every device.
      chmod u+w ../../../devices
      mkdir -p ../../../devices/gts9uwifi/rootfs/etc
      cp -r ${./calibration} ../../../devices/gts9uwifi/rootfs/etc/braun
    '';
    meta = old.meta // { platforms = lib.platforms.linux; };
  });
  cross = buildPkgs.pkgsCross.aarch64-multiplatform;
  libraries = lib.makeLibraryPath [ pkgs.stdenv.cc.libc pkgs.stdenv.cc.cc.lib ];
in
(package cross).overrideAttrs (old: {
  nativeBuildInputs = old.nativeBuildInputs ++ [ buildPkgs.patchelf ];
  postFixup = (old.postFixup or "") + ''
    for program in "$out"/bin/*; do
      patchelf --set-interpreter ${pkgs.stdenv.cc.bintools.dynamicLinker} --set-rpath ${libraries} "$program"
    done
  '';
  disallowedReferences = [ cross.stdenv.cc.libc cross.stdenv.cc.cc.lib ];
  # The tests cannot run in a cross-build, so they run in this one.
  passthru = (old.passthru or { }) // { tests.x86_64 = package buildPkgs; };
})
