# The three programs between the DSP with the sensors and Denial, in the versions
# and with the patches of the Tab S9 Ultra's port (packaging/sensors). Both Galaxy
# tablets use them: the Tab S9 Ultra (audio DSP) and the Tab S6 (sensor DSP).
# lightBoard: a board, by its compatible, that has Samsung's light stream
# "auto_brightness" in place of Qualcomm's. Without it: the Tab S9 Ultra.
# hexagonrpcPatches: more patches for one board.
{ pkgs, port, lightBoard ? null, hexagonrpcPatches ? [ ] }:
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
    ] ++ hexagonrpcPatches;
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
  } // lib.optionalAttrs (lightBoard != null) {
    # SSC_LIGHT_TYPE asks for another stream by hand, to find the right one.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/libssc-sensor-light.c \
        --replace-fail '"samsung,gts9uwifi"' '"${lightBoard}"' \
        --replace-fail '	gsize offset;' '	gsize offset;

      	if (g_getenv ("SSC_LIGHT_TYPE"))
      		return g_getenv ("SSC_LIGHT_TYPE");'
    '';
  });
  iio-sensor-proxy = (cross.callPackage (recipe "iio-sensor-proxy") {
    inherit stdenv libssc;
    inherit (pkgs) libgudev systemd polkit;
  }).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ (patch "fix-early-ssc-claim-race") ];
    doInstallCheck = false;
  });
}
