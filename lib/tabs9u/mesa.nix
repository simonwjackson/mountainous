# Mesa for the tablet's Adreno 740 (freedreno, turnip), newer than the system's
# nixpkgs. The Korri project does the same for the AYN Thor, which has the same
# GPU: its expression takes the recipe from its input `mesa-nixpkgs` and builds
# it with the packages of the system. This is that same package (same store
# path), so nothing has to be built twice. A newer one comes with a newer
# `korri-asama`.
#
# The finished Mesa of nixos-unstable is in cache.nixos.org, but it does not
# load here: its libgallium asks for GLIBC_2.43 (acosf, asinf, atan2f) and
# every program of the system runs with glibc 2.42 (checked 2026-12-23, 26.3.3).
#
# Why newer than 26.2.3: with that one Chromium on OpenGL made the GPU write to
# bad addresses. 26.3.1 changes SP_DBG_ECO_CNTL of the A740 (Mesa !46051) and
# 26.3.2 corrects an overflow tag of the visibility stream.
{ pkgs, inputs }:
let
  korri = inputs.korri-asama;
in
pkgs.callPackage "${korri}/nix/devices/thor/sm8550/mesa" {
  mesaNixpkgs = korri.inputs.mesa-nixpkgs;
}
