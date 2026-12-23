# mautrix-teams, a Matrix-Microsoft Teams puppeting bridge on mautrix-go
# bridgev2 (github.com/YourSandwich/mautrix-teams, a community bridge, not
# in nixpkgs), from the release tag that the flake input mautrix-teams-src
# pins. It signs in with Microsoft's own Teams client id (device code or a
# pasted browser redirect), so it needs no Azure app.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. CGO stays on for go-sqlite3, which the binary links even though
# the bridge here uses PostgreSQL. Same recipe as modules/matrix/_packages/mautrix-telegram.
{
  lib,
  # mautrix-go 0.34 imports encoding/json/v2, a default from Go 1.27 on.
  buildGo127Module,
  src,
}:
buildGo127Module {
  pname = "mautrix-teams";
  version = "34.1";
  inherit src;

  vendorHash = "sha256-gD/9VvPyr1+OJr77LesNULuqqlLZbGp6fmx+t+Pbx9Q=";

  subPackages = [ "cmd/mautrix-teams" ];
  tags = [ "goolm" ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v34.1"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-teams" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-teams v34.1 ' <<<"$version"
  '';

  meta = {
    description = "Matrix-Microsoft Teams puppeting bridge (Go, bridgev2)";
    homepage = "https://github.com/YourSandwich/mautrix-teams";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-teams";
  };
}
