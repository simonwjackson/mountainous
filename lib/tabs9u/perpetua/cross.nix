# Builds small C programs for the tablet on an x86_64 machine: clang makes the
# code, and the libraries are the aarch64 ones of the system itself. So nothing
# needs an aarch64 builder, and the programs bring no second glibc.
{ pkgs }:
let
  buildPkgs = import pkgs.path { system = "x86_64-linux"; };
  cross = import pkgs.path {
    system = "x86_64-linux";
    crossSystem.config = "aarch64-unknown-linux-gnu";
  };
  inherit (cross) buildPackages;
  libc = pkgs.stdenv.cc.libc;
  bintools = buildPackages.wrapBintoolsWith {
    bintools = buildPackages.llvmPackages.bintools-unwrapped;
    inherit libc;
  };
  cc = buildPackages.wrapCCWith {
    cc = buildPkgs.llvmPackages.clang-unwrapped;
    inherit bintools libc;
    # crtbegin.o, libgcc and libstdc++ of the system's own compiler.
    gccForLibs = pkgs.stdenv.cc.cc;
    extraPackages = [ ];
    extraBuildCommands = ''
      echo "-rtlib=libgcc -B${pkgs.stdenv.cc.cc}/lib/gcc/aarch64-unknown-linux-gnu/${pkgs.stdenv.cc.cc.version}" >> $out/nix-support/cc-cflags
      rsrc=$out/resource-root
      mkdir $rsrc
      ln -s ${pkgs.lib.getLib buildPkgs.llvmPackages.clang-unwrapped}/lib/clang/*/include $rsrc/
      echo "-resource-dir=$rsrc" >> $out/nix-support/cc-cflags
    '';
  };
in
{
  inherit cross buildPkgs;
  stdenv = cross.overrideCC cross.stdenv cc;
}
