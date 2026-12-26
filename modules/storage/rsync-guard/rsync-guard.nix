# An `rsync` in front of the real one that refuses --delete into /, a home
# folder or ~/code, whatever the spelling of the path, and says why
# (rsync-guard.py). Everything else goes to the real rsync.
#
# It stands on the PATH of the machine, so it also holds for a copy that
# another machine sends here. It does not hold for a rsync that somebody names
# by its store path or takes from `nix shell`: it stops an accident, not a will.
{
  perSystem =
    { pkgs, ... }:
    let
      guard = pkgs.callPackage ./_package.nix { };
    in
    {
      packages.rsync-guard = guard;
      checks.rsync-guard = pkgs.runCommand "rsync-guard-check" { } ''
        ${pkgs.python3}/bin/python3 ${./_tests/test_rsync_guard.py} ${guard}/bin/rsync
        touch $out
      '';
    };

  nixos.modules.rsync-guard =
    { lib, pkgs, ... }:
    {
      environment.systemPackages = [ (lib.hiPrio (pkgs.callPackage ./_package.nix { })) ];
    };
}
