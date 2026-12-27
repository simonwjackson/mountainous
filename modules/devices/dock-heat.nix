# The watched build on the dock (scripts/dock-heat): only its test.
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.dock-heat-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ../../scripts/dock-heat/_tests/dock-heat-vm.nix { inherit pkgs; }
      );
    };
}
