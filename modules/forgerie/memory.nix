# The chat server when memory runs out: _lib/memory.nix.
{ ... }:
let
  memory = import ./_lib/memory.nix;
in
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.forgerie-memory = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/memory-vm.nix { inherit lib pkgs memory; }
      );
    };
  nixos.modules.forgerie.imports = [
    (memory {
      user = "forgerie";
      uid = 1001;
    })
  ];
}
