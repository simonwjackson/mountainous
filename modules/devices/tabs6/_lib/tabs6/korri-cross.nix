# Korri for rokko with korrid and the `korri` CLI cross-compiled on x86_64:
# under emulation the two take hours. Korri's modules and their asserts read
# korri.packages.<system>, so the package set itself carries the cross builds.
# Their runtime closure is the native one (korri nix/cross-aarch64/toolchain.nix).
#
# Drop this when Korri's own aarch64-linux packages are the cross builds
# (korri docs/briefs/2026-12-07-cross-release-spike.md).
{ korri, previous }:
let
  inherit (korri) inputs;
  pkgs = import inputs.nixpkgs {
    system = "x86_64-linux";
    overlays = [ inputs.rust-overlay.overlays.default ];
  };
  cross = import "${korri}/nix/cross-aarch64/toolchain.nix" {
    inherit pkgs;
    targetPkgs = inputs.nixpkgs.legacyPackages.aarch64-linux;
  };
  # What services/korrid/package.nix sets for `crossTarget`. The CLI's package
  # has no such argument yet, so its crane carries the same settings.
  crossArgs = cross.env // {
    CARGO_BUILD_TARGET = cross.triple;
    "CARGO_TARGET_${cross.envTripleUpper}_RUSTFLAGS" = "-C link-arg=-fuse-ld=bfd";
    doCheck = false;
  };
  cliCrane.mkLib = pkgs: {
    overrideToolchain = _:
      let
        craneLib = (inputs.crane.mkLib pkgs).overrideToolchain cross.rustToolchain;
      in
      craneLib // {
        buildDepsOnly = args: craneLib.buildDepsOnly (args // crossArgs);
        buildPackage = args: craneLib.buildPackage (args // crossArgs // {
          dontStrip = true;
          postInstall = ''
            ${cross.fixElf}/bin/korri-cross-fix-elf korrid "$out/bin/korri" "$out/bin/korri"
            ${cross.strip} -S -p "$out/bin/korri"
            ${pkgs.qemu-user}/bin/qemu-aarch64 "$out/bin/korri" --help > /dev/null
          '';
        });
      };
  };
  korriCli = import "${korri}/clients/cli/package.nix" {
    inherit pkgs;
    inherit (inputs) proseql;
    crane = cliCrane;
  };
  # Korri's flake again, with this set as its `self`.
  self = outputs // korri.sourceInfo // {
    inherit inputs outputs self;
    inherit (korri) outPath sourceInfo;
    _type = "flake";
    packages = outputs.packages // {
      aarch64-linux = outputs.packages.aarch64-linux // {
        korrid = korri.packages.x86_64-linux.korrid-aarch64-cross;
        korri = korriCli;
        # The InputPlumber the tablet already runs: same program, and its
        # compile is the one left that has no cross build. The newer pin only
        # changes how a generic DirectInput pad is mapped when it reconnects.
        inherit (previous.packages.aarch64-linux) inputplumber-korri tabs6-inputplumber-data;
      };
    };
  };
  outputs = (import "${korri}/flake.nix").outputs (inputs // { inherit self; });
in
self
