# mautrix-whatsapp, the Matrix-WhatsApp puppeting bridge (bridgev2), from the
# release tag that the flake input mautrix-whatsapp-src pins. nixpkgs has
# 26.09; WhatsApp drops old web clients ("client outdated"), so the fleet
# follows upstream's monthly release.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. CGO stays on for go-sqlite3 and go.mau.fi/webp (its own libwebp
# sources), which the binary links even though the bridge here uses
# PostgreSQL. Same recipe as modules/matrix/_packages/mautrix-telegram.
{
  lib,
  # mautrix-go 0.34 imports encoding/json/v2, a default from Go 1.27 on.
  buildGo127Module,
  src,
}:
buildGo127Module {
  pname = "mautrix-whatsapp";
  version = "26.12";
  inherit src;

  vendorHash = "sha256-wKhwwUMlRWqz2snzlfqp2EwabQuus3ZhHpzIf3g2Mes=";

  subPackages = [ "cmd/mautrix-whatsapp" ];
  tags = [ "goolm" ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.2612.0"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-whatsapp" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-whatsapp v26.12 ' <<<"$version"
  '';

  meta = {
    description = "Matrix-WhatsApp puppeting bridge (bridgev2)";
    homepage = "https://github.com/mautrix/whatsapp";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-whatsapp";
  };
}
