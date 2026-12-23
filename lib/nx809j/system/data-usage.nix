# divergence counts mobile data per SIM and billing cycle, and warns and
# cuts mobile data off at the SIM's limit (slices 1 and 2 of the Data Saver
# design, 2026-12-23): the bytes of dmail's data link (cell0), every 10 s
# while the session is up (1 s near the limit), kept by local day in
# /var/lib/divergence/usage.json, served on the system bus as
# org.divergence.Usage1; the cut-off is dmail's Data1.SetEnabled(false).
# It runs as its own user in group dmail. No limit is set by default.
#
# From recompithecus/phonewave local/data-usage (flake input
# nx809j-phonewave-data-usage), which sits on local/dmail-nm-link, the branch
# ./mobile-data.nix takes dmail from. Installs what its Makefile installs,
# minus the sysusers file and the tail rule: the user is declared here, and
# the unit is turned on here.
#
# Roll back: remove this file from ./configuration.nix and the input. The
# count stays in /var/lib/divergence.
{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  src = "${inputs.nx809j-phonewave-data-usage}/services/modem/divergence";
  divergence = pkgs.rustPlatform.buildRustPackage {
    pname = "divergence";
    version = "0.1.0-unstable-2026-12-23";
    inherit src;
    cargoLock.lockFile = "${src}/Cargo.lock";

    postInstall = ''
      install -Dm644 packaging/divergence.service $out/lib/systemd/system/divergence.service
      substituteInPlace $out/lib/systemd/system/divergence.service \
        --replace-fail /usr/bin/divergence "$out/bin/divergence"
      install -Dm644 packaging/org.divergence.conf $out/share/dbus-1/system.d/org.divergence.conf
      install -Dm644 packaging/org.divergence.policy $out/share/polkit-1/actions/org.divergence.policy
    '';

    meta = {
      description = "Phonewave's mobile data count per SIM and billing cycle, from dmail's data link";
      homepage = "https://github.com/recompithecus/phonewave/tree/local/data-usage/services/modem/divergence";
      license = lib.licenses.mit;
      platforms = [ "aarch64-linux" ];
      mainProgram = "divergence";
    };
  };
in
{
  users.users.divergence = {
    isSystemUser = true;
    group = "divergence";
    # dmail's bus policy lets group dmail read Data1 and Modem1.
    extraGroups = [ "dmail" ];
    description = "Mobile data usage";
  };
  users.groups.divergence = { };

  services.dbus.packages = [ divergence ];
  systemd.packages = [ divergence ];
  # The CLI-less daemon on PATH for a look, and its polkit action in
  # /run/current-system/sw/share/polkit-1/actions.
  environment.systemPackages = [ divergence ];

  systemd.services.divergence.wantedBy = [ "multi-user.target" ];
}
