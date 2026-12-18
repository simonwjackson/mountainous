# mautrix-signal, the Matrix-Signal puppeting bridge, from the release tag
# that the flake input mautrix-signal-src pins, linked against the
# libsignal-ffi that this tag's pkg/libsignalgo needs (flake input
# libsignal-src). nixpkgs has an older bridge (26.09) on an older libsignal
# (0.102.2); Signal's servers stop accepting old libsignal clients, so the
# two move together here. Move both tags, the vendorHash and the
# libsignal cargo hash together; checks.matrix-signal and the install check
# below fail when the libsignal tag and the bridge's
# pkg/libsignalgo/signalversion disagree.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. libsignal-ffi is a Rust shared library; the Go code links it with
# -lsignal_ffi -lstdc++ (pkg/libsignalgo/cflags.go).
{
  lib,
  stdenv,
  # mautrix-go 0.34 imports encoding/json/v2, a default from Go 1.27 on.
  buildGo127Module,
  libsignal-ffi,
  rustPlatform,
  zlib,
  src,
  libsignalSrc,
}:
let
  libsignalVersion = "0.109.3";

  # nixpkgs' recipe (boringssl, protobuf, the shared-library patch) on the
  # libsignal tag this bridge needs.
  libsignal = libsignal-ffi.overrideAttrs (
    finalAttrs: _: {
      version = libsignalVersion;
      src = libsignalSrc;
      cargoDeps = rustPlatform.fetchCargoVendor {
        inherit (finalAttrs) pname version src;
        hash = "sha256-3zwL5rewR8bUwlEcqOPiOCgSW13AmLWrfr8rrvMyM6E=";
      };
    }
  );
in
buildGo127Module {
  pname = "mautrix-signal";
  version = "26.12";
  inherit src;

  vendorHash = "sha256-/mpB28RxsxtQqOB+5PlPV4/6QLLVdIGaTIows5RL2OM=";

  subPackages = [ "cmd/mautrix-signal" ];
  tags = [ "goolm" ];
  buildInputs = [
    libsignal
    zlib
    stdenv.cc.cc.lib
  ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.2612.0"
  ];

  # The tag must need the libsignal built above.
  postPatch = ''
    grep -F 'const Version = "v${libsignalVersion}"' pkg/libsignalgo/signalversion/*.go
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-signal" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-signal v26.12 ' <<<"$version"
  '';

  passthru.libsignal-ffi = libsignal;

  meta = {
    description = "Matrix-Signal puppeting bridge";
    homepage = "https://github.com/mautrix/signal";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-signal";
  };
}
