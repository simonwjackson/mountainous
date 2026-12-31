# packaging/launch/static.sh's self-contained musl target, with the source's
# own locked Rust toolchain and Cargo dependencies. No emulation on the host.
source:
let
  pkgs = import source.inputs.nixpkgs {
    system = "x86_64-linux";
    overlays = [ source.inputs.rust-overlay.overlays.default ];
  };
  target = "aarch64-unknown-linux-musl";
  rust = pkgs.rust-bin.stable.latest.minimal.override { targets = [ target ]; };
  crane = (source.inputs.crane.mkLib pkgs).overrideToolchain rust;
in
crane.buildPackage {
  pname = "forgerie-launch";
  version = source.shortRev;
  src = source.outPath;
  FORGERIE_LAUNCH_COMMIT = source.rev;
  CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER = "rust-lld";
  CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS = "-Clink-self-contained=yes";
  cargoExtraArgs = "--locked -p forgerie-launch --target ${target}";
  cargoArtifacts = null;
  doCheck = false;
  dontStrip = true;
  installPhaseCommand = ''
    bin=target/${target}/release/forgerie-launch
    ${pkgs.binutils}/bin/readelf -h "$bin" | grep 'Machine:.*AArch64'
    if ${pkgs.binutils}/bin/readelf -l "$bin" | grep INTERP; then exit 1; fi
    install -Dm755 "$bin" "$out/bin/forgerie-launch"
  '';
}
