# mautrix-discord, the Matrix-Discord puppeting bridge, from the commit that
# the flake input mautrix-discord-src pins. It is a legacy mautrix-go bridge,
# not bridgev2 (see modules/matrix/_lib/matrix-bridge.nix, layout "legacy").
#
# TODO: go back to a release tag at the first one after 0.7.7. The release
# 0.7.7 cannot connect since 23 December 2026: it calls itself Chrome 144 but
# opens its connections like Chrome 120, and Discord's front answers 403
# ("internal network error", 40333) to that, on its main page too. This commit
# takes both from one place (beeper/discordgo#13). It leaves the database as it
# is, so 0.7.7 can still read it.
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
  release = "0.7.7";
  commit = "49b87fa6389ba8443e209f24abc7ab3a79b0e962";
  # Only the meta changes, so the drv (and its cache entry) is nixpkgs' own.
  libolm = olm.overrideAttrs (old: {
    meta = old.meta // {
      knownVulnerabilities = [ ];
    };
  });
in
buildGo127Module {
  pname = "mautrix-discord";
  version = "${release}-unstable-2026-12-23";
  inherit src;

  vendorHash = "sha256-X8+1BEKwIKd24MFOlWSdh4ce6MF0CY1AA7LMkWdYzu0=";

  buildInputs = [ libolm ];
  ldflags = [
    "-s"
    "-w"
    "-X"
    "main.Commit=${commit}"
  ];

  # The tests need network access.
  doCheck = false;

  doInstallCheck = true;
  installCheckPhase = ''
    version=$("$out/bin/mautrix-discord" --version 2>&1) || true
    echo "$version"
    grep -F 'mautrix-discord ${release}+dev.${lib.substring 0 8 commit}' <<<"$version"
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
