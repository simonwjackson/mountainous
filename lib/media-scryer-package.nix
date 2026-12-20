{ inputs, pkgs }:
inputs.nix-extras.packages.${pkgs.stdenv.hostPlatform.system}.scryer-source.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    ../modules/scryer-nzbfast.patch
    ../modules/scryer-import.patch
    ../modules/media-acquisition-expiry.patch
  ];
})
