{ inputs, pkgs }:
inputs.nix-extras.packages.${pkgs.stdenv.hostPlatform.system}.scryer-source.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    ../scryer-nzbfast.patch
    ../scryer-import.patch
  ];
})
