{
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
      ./patches/0001-kms-implicit-gbm.patch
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
    postInstall = ''
      test -x "$out/bin/deniald"
      "$out/bin/deniald" --version | grep -F "deniald ${version} (build ${version}; Flutter Engine ABI "
    '';
    meta = old.meta // {
      platforms = [
        "aarch64-linux"
        "x86_64-linux"
      ];
    };
  })
