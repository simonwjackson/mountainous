# denial-portal, Denial's xdg-desktop-portal backend, built from the
# Denial tree as compositor.nix builds deniald: the same workspace and
# lock, the portal alone. package.nix installs it over the Arch release's
# copy, which has no file chooser (the fork's local/file-chooser).
{
  callPackage,
  denialSource,
  version,
}:
(callPackage "${denialSource}/nix/compositor.nix" {
  src = denialSource;
  inherit version;
  buildIdentity = version;
}).overrideAttrs
  (old: {
    pname = "denial-portal";
    cargoBuildFlags = [
      "-p"
      "denial-portal"
    ];
    # Its tests that need a session bus skip without DENIAL_PORTAL_TEST_BUS;
    # the rest run here.
    cargoTestFlags = [
      "-p"
      "denial-portal"
    ];
    postInstall = ''
      test -x "$out/bin/denial-portal"
    '';
    # compositor.nix's postFixup sets deniald's RUNPATH; the portal opens
    # no library by name.
    postFixup = "";
    meta = old.meta // {
      mainProgram = "denial-portal";
      platforms = [
        "aarch64-linux"
        "x86_64-linux"
      ];
    };
  })
