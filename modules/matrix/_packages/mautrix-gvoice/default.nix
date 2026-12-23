# mautrix-gvoice, the Matrix-Google Voice puppeting bridge, from the release
# tag that the flake input mautrix-gvoice-src pins. Not in nixpkgs.
#
# Built with goolm, mautrix's pure-Go Olm: no libolm, which nixpkgs marks
# insecure. CGO stays on for go-sqlite3, which the binary links even though
# the bridge here uses PostgreSQL.
#
# Electron is left out on purpose, as in upstream's own Docker image: the
# bridge looks for `electron` on PATH only to sign outgoing messages, and runs
# without it. See modules/matrix/matrix-gvoice.nix.
{
  lib,
  # mautrix-go 0.34 imports encoding/json/v2, a default from Go 1.27 on.
  buildGo127Module,
  src,
}:
buildGo127Module {
  pname = "mautrix-gvoice";
  version = "26.12";
  inherit src;

  vendorHash = "sha256-4xiw/jL6mSablGsqV14CPuLOP6vst/kxhbS80mLdrCU=";

  subPackages = [ "cmd/mautrix-gvoice" ];
  tags = [ "goolm" ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.2612.0"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-gvoice" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-gvoice v26.12 ' <<<"$version"
  '';

  meta = {
    description = "Matrix-Google Voice puppeting bridge";
    homepage = "https://github.com/mautrix/gvoice";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-gvoice";
  };
}
