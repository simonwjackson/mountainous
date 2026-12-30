# The source that nixpkgs calls Tailscale 1.102.4 is 1.102.3: its commit 00880113
# (2026-09-10) raised the version and kept the hash. So the fix of 1.102.4 is missing
# (tailscale 14449d9e, "preserve peer deltas on expiry"): when the key of any node in
# the tailnet ends, every machine goes back to the list of nodes that it had when it
# last got a whole one, and forgets who joined or moved since.
#
# 1.102.5 is the smallest step: same Go, same modules. The hash is of the commit that
# the tag names, 5fb2a81b, made from Tailscale's own git repository; nixpkgs has the same
# one. Any other version passes through, so this ends with the next nixpkgs.
#
# checks.tailscale-expiry shows both beside each other.
let
  overlay = _final: prev: {
    tailscale =
      if prev.tailscale.version != "1.102.4" then
        prev.tailscale
      else
        prev.tailscale.overrideAttrs (old: {
          version = "1.102.5";
          src = prev.fetchFromGitHub {
            owner = "tailscale";
            repo = "tailscale";
            rev = "5fb2a81b065b0a0bbbfc67ab20a0d9c6a1108115";
            hash = "sha256-gm5NN4IqR7epks8WjncQBsPYaPsH+ooXporzpuCEac0=";
          };
          # The number alone said nothing. So the source and the program are asked.
          postPatch = (old.postPatch or "") + ''
            test "$(cat VERSION.txt)" = 1.102.5
          '';
          postFixup = (old.postFixup or "") + ''
            grep -q "ignoring netmap expiry" $out/bin/.tailscaled-wrapped
          '';
        });
  };
in
{
  nixos.modules.base.nixpkgs.overlays = [ overlay ];

  perSystem =
    { lib, pkgs, ... }:
    let
      fixed = pkgs.extend overlay;
    in
    {
      packages = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        tailscale-fixed = fixed.tailscale;
      };
      checks = lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
        tailscale-expiry = import ./_tests/tailscale-expiry.nix {
          inherit pkgs;
          old = pkgs.tailscale;
          new = fixed.tailscale;
        };
      };
    };
}
