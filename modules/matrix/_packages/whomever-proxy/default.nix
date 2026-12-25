# whomever-proxy: link previews and GIFs for Whomever, Simon's messenger; see
# main.go.
# Its tests, with real servers on loopback, run in the build.
{ lib, buildGoModule }:
buildGoModule {
  pname = "whomever-proxy";
  version = "1.0.0";
  src = lib.sourceFilesBySuffices ./. [
    ".go"
    "go.mod"
    "go.sum"
  ];
  vendorHash = "sha256-Vwyoa7OrI8dtRau/oCaGn1JmpOmasdfL2C3pSXjTSqU=";
  # Go's own resolver, which reads only /etc/hosts and /etc/resolv.conf.
  env.CGO_ENABLED = "0";
  ldflags = [
    "-s"
    "-w"
  ];
  meta = {
    description = "Link previews for the Whomever messenger";
    platforms = lib.platforms.linux;
    mainProgram = "whomever-proxy";
  };
}
