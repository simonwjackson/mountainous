# rokko's kernel: Perpetua 7.4.0 (perpetua.nix) in place of Korri's 7.3.4.
# LAST KNOWN GOOD on the ESP stays Korri 7.3.4.
{ inputs, korriGuest, lib, pkgs, ... }:
let
  kernel = import ./perpetua.nix {
    pkgs = import pkgs.path { system = "x86_64-linux"; };
    inherit inputs korriGuest;
  };
in
{
  # Korri forces its own kernel at priority 50. Retain the board module,
  # including its Iris option, ESP install hook and boot counter.
  boot.kernelPackages = lib.mkOverride 40 (pkgs.linuxPackagesFor kernel);
  # NixOS infers bzImage from the build platform, not the arm64 target.
  system.boot.loader.kernelFile = lib.mkForce "Image";
  services.korriProduct.kernel.overrideReason = lib.mkForce
    "The SM-T860 runs Perpetua 7.4.0 with Korri's product configuration (accepted 2026-12-31).";
}
