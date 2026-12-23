# nixpkgs' whisper-cpp builds ggml's CPU backend for the architecture's
# baseline (GGML_NATIVE off, no arch flags): on aarch64 plain Armv8.0, with
# no dot product, fp16 or i8mm. On asama (Oryon, SM8850) this build is
# 1.8x faster: whisper-bench tiny, 6 threads, encode 265 ms against 480 ms
# (2026-12-21). ggml's own GGML_CPU_ALL_VARIANTS was tried and is slower
# there (1132 ms): it picks the SVE/SME variant, and SVE is 128 bits wide on
# that core. The build needs an Armv8.6 CPU with i8mm; x86_64 is unchanged.
{ lib, stdenv, whisper-cpp }:
if !stdenv.hostPlatform.isAarch64 then
  whisper-cpp
else
  whisper-cpp.overrideAttrs (old: {
    pname = "whisper-cpp-armv8.6";
    cmakeFlags = (old.cmakeFlags or [ ]) ++ [
      (lib.cmakeFeature "GGML_CPU_ARM_ARCH" "armv8.6-a+dotprod+i8mm+fp16")
    ];
  })
