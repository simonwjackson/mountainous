# mautrix-linkedin, the Matrix-LinkedIn puppeting bridge (Go, bridgev2), from
# the release tag that the flake input mautrix-linkedin-src pins. Not in
# nixpkgs.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. CGO stays on for go-sqlite3, which the binary links even though
# the bridge here uses PostgreSQL. Same recipe as modules/matrix/_packages/mautrix-gvoice.
{
  lib,
  buildGo127Module,
  src,
}:
buildGo127Module {
  pname = "mautrix-linkedin";
  version = "26.11";
  inherit src;

  vendorHash = "sha256-mjL+Dyq/f1A1nShVXo0TH5VxuVFNvsG45OnUSfpW6O0=";

  subPackages = [ "cmd/mautrix-linkedin" ];
  tags = [ "goolm" ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.2611.0"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-linkedin" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-linkedin v26.11 ' <<<"$version"
  '';

  meta = {
    description = "Matrix-LinkedIn puppeting bridge (Go, bridgev2)";
    homepage = "https://github.com/mautrix/linkedin";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-linkedin";
  };
}
