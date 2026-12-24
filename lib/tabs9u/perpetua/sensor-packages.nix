# The three programs between the audio DSP and Denial, in the versions and with
# the patches that the port runs on this tablet (packaging/sensors).
{ pkgs, port }:
let
  inherit (pkgs) lib;
  inherit (import ./cross.nix { inherit pkgs; }) stdenv cross;
  recipe = name: "${pkgs.path}/pkgs/by-name/${lib.substring 0 2 name}/${name}/package.nix";
  patch = name: "${port}/sensors/${name}.patch";
in
rec {
  hexagonrpc = (cross.callPackage (recipe "hexagonrpc") { inherit stdenv; json_c = null; }).overrideAttrs {
    version = "0.4.0";
    src = cross.fetchFromGitHub {
      owner = "linux-msm";
      repo = "hexagonrpc";
      tag = "v0.4.0";
      hash = "sha256-OC6wXBCIW4XznWG0zzxRK3BzWMVK2Jq/gTL36sJV1PE=";
    };
    outputs = [ "out" ];
    postInstall = "";
    patches = map patch [
      "support-samsung-sensor-registry-writes"
      "fix-fwrite-arity"
      "add-apps-std-rename"
      "raise-listener-inbuf-limit"
    ];
  };
  libssc = (cross.callPackage (recipe "libssc") {
    inherit stdenv;
    inherit (pkgs) glib libqmi;
  }).overrideAttrs (old: {
    # protobufc is a compiler for this machine and a library for the tablet.
    buildInputs = [ pkgs.glib pkgs.protobufc ];
    # Its version script names functions that it does not have. Only lld minds.
    env = (old.env or { }) // { NIX_LDFLAGS = "--undefined-version"; };
    patches = (old.patches or [ ]) ++ map patch [
      "fix-ssc-sync-wait-busy-loop"
      "use-samsung-auto-brightness"
    ];
  });
  iio-sensor-proxy = (cross.callPackage (recipe "iio-sensor-proxy") {
    inherit stdenv libssc;
    inherit (pkgs) libgudev systemd polkit;
  }).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ (patch "fix-early-ssc-claim-race") ];
    doInstallCheck = false;
  });
}
