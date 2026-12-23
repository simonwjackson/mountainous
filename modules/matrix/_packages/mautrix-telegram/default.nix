# mautrix-telegram, the Matrix-Telegram puppeting bridge: the Go (bridgev2)
# rewrite, from the release tag that the flake input mautrix-telegram-src
# pins. nixpkgs' mautrix-telegram is the old Python bridge (0.15), so it is
# not used.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. CGO stays on for go-sqlite3, which the binary links even though
# the bridge here uses PostgreSQL. Same recipe as modules/matrix/_packages/mautrix-gvoice.
{
  lib,
  # mautrix-go 0.34 imports encoding/json/v2, a default from Go 1.27 on.
  buildGo127Module,
  src,
}:
buildGo127Module {
  pname = "mautrix-telegram";
  version = "26.12";
  inherit src;

  vendorHash = "sha256-84NDhpbqWoMlXIZCUS/XXi5glP0odiiX+zJ8uBfXfxQ=";

  subPackages = [ "cmd/mautrix-telegram" ];
  tags = [ "goolm" ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.2612.0"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-telegram" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-telegram v26.12 ' <<<"$version"
  '';

  meta = {
    description = "Matrix-Telegram puppeting bridge (Go, bridgev2)";
    homepage = "https://github.com/mautrix/telegram";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-telegram";
  };
}
