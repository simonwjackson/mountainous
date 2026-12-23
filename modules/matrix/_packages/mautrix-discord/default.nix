# mautrix-discord, the Matrix-Discord puppeting bridge, from the release tag
# that the flake input mautrix-discord-src pins. It is a legacy mautrix-go
# bridge, not bridgev2 (see modules/matrix/_lib/matrix-bridge.nix, layout "legacy").
#
# No goolm here: the bridge pins the old mautrix-go bridge framework, whose
# crypto/olm is only the cgo binding to libolm. nixpkgs marks libolm 3.2.16
# insecure (deprecated upstream; CVE-2024-45191, -45192, -45193 are timing
# side channels in its crypto code). This package alone permits it, for the
# bridge's end-to-end encryption with Simon's own clients on a tailnet-only
# server; the rest of the fleet still refuses libolm. Move to the bridgev2
# rewrite (goolm) when upstream releases it.
#
# CGO is on for libolm and go-sqlite3, which the binary links even though
# the bridge here uses PostgreSQL.
{
  lib,
  buildGo127Module,
  olm,
  src,
}:
let
  # Only the meta changes, so the drv (and its cache entry) is nixpkgs' own.
  libolm = olm.overrideAttrs (old: {
    meta = old.meta // {
      knownVulnerabilities = [ ];
    };
  });
in
buildGo127Module {
  pname = "mautrix-discord";
  version = "0.7.7";
  inherit src;

  vendorHash = "sha256-mCOnIKFt0sEB/vR94j8oo2feIsRcpQ4w9rEchR6lLG8=";

  buildInputs = [ libolm ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Tag=v0.7.7"
  ];

  # The tests need network access.
  doCheck = false;

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-discord" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-discord 0.7.7 ' <<<"$version"
  '';

  passthru = { inherit libolm; };

  meta = {
    description = "Matrix-Discord puppeting bridge (legacy mautrix-go)";
    homepage = "https://github.com/mautrix/discord";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "mautrix-discord";
  };
}
