# mautrix-instagram, the Matrix-Instagram puppeting bridge (bridgev2): the
# Instagram program of mautrix-meta, from the release tag that the flake input
# mautrix-meta-src pins. nixpkgs has 26.09; Instagram's private API moves, and
# 26.12 fixes its native login, so the fleet follows upstream's monthly
# release.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. CGO stays on for go-sqlite3, which the binary links even though
# the bridge here uses PostgreSQL. Same recipe as packages/mautrix-whatsapp.
{
  lib,
  # mautrix-go 0.34 imports encoding/json/v2, a default from Go 1.27 on.
  buildGo127Module,
  src,
}:
buildGo127Module {
  pname = "mautrix-instagram";
  version = "26.12";
  inherit src;

  vendorHash = "sha256-4pUN3cR837PAkehP1OKivibrnfGaD3q/MG9KGgM/mPU=";

  subPackages = [ "cmd/mautrix-instagram" ];
  tags = [ "goolm" ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.2612.0"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-instagram" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-instagram v26.12 ' <<<"$version"
  '';

  meta = {
    description = "Matrix-Instagram puppeting bridge (bridgev2)";
    homepage = "https://github.com/mautrix/meta";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-instagram";
  };
}
