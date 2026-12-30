{
  lib,
  stdenv,
  callPackage,
  denialSource,
  version,
}:
(callPackage "${denialSource}/nix/compositor.nix" {
  src = denialSource;
  inherit version;
  buildIdentity = version;
}).overrideAttrs
  (old: {
    pname = "deniald";
    # The embedder loads the unchanged engine from the release bundle at runtime.
    # The Rust crate and its generated protocol/FFI definitions come from this tag.
    patches = [
      ./patches/netgate-report.patch
      ./patches/0002-virtual-output.patch
      ./patches/0003-input-output-binding.patch
      ./patches/0004-dynamic-virtual-output.patch
      ./patches/0005-virtual-output-geometry.patch
    ];
    patchFlags = [ "-p2" ]; # sourceRoot is source/compositor
    cargoBuildFlags = [
      "--features"
      "flutter"
      "--bin"
      "deniald"
    ];
    cargoTestFlags = [
      "--features"
      "flutter"
      "--bin"
      "deniald"
    ];
    # The fleet's Nix builds run as the first to go when memory is short
    # (OOMScoreAdjust 1000, modules/fleet/launch). These two tests lower that
    # to 200 for a child, which only root may do; on a device deniald starts
    # below 200.
    checkFlags = (old.checkFlags or [ ]) ++ [
      "--skip=memory_protection::tests::a_launched_application_is_killable"
      "--skip=memory_protection::tests::a_running_child_is_killable"
    ];
    # One at a time: a test that starts a program holds the other tests' open
    # sockets for a moment, and then "a client that leaves" has not left.
    dontUseCargoParallelTests = true;
    postInstall = ''
      test -x "$out/bin/deniald"
      # Cross-compiled, it cannot run here; package.nix makes the same check.
      ${lib.optionalString (stdenv.buildPlatform.canExecute stdenv.hostPlatform) ''
      "$out/bin/deniald" --version | grep -F "deniald ${version} (build ${version}; Flutter Engine ABI "
      ''}
    '';
    meta = old.meta // {
      platforms = [
        "aarch64-linux"
        "x86_64-linux"
      ];
    };
  })
