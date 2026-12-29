# The programs of the emergency kit, from one pinned nixpkgs. ./setup links them as ./tools.
# bw must be 2026.10.1 or newer: older ones cannot open accounts made on Vaultwarden 1.38.
{ system ? builtins.currentSystem }:
let
  pkgs = import (builtins.getFlake "github:NixOS/nixpkgs/08188e72276848880a783b2a36619fe3766f3173") { inherit system; };
  inherit (pkgs) lib;
  typelibs = lib.makeSearchPathOutput "out" "lib/girepository-1.0"
    (with pkgs; [ glib gobject-introspection gtk4 pango gdk-pixbuf graphene harfbuzz ]);
  python = pkgs.python3.withPackages (p: [ p.pygobject3 ]);
in
pkgs.buildEnv {
  name = "emergency-kit-programs";
  paths = [
    pkgs.age pkgs.restic pkgs.bitwarden-cli
    (lib.getBin pkgs.util-linux)
    (pkgs.writeShellScriptBin "kit-python" ''
      export GI_TYPELIB_PATH=${typelibs}
      exec ${python}/bin/python3 "$@"
    '')
  ];
  pathsToLink = [ "/bin" ];
}
