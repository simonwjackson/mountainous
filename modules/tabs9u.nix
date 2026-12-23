{ config, lib, ... }:
let
  host = config.flake.nixosConfigurations.tabs9u.config;
  images = host.system.build.tabs9uImages;
in {
  nixos.modules.tabs9u = { imports = [ ../lib/tabs9u/board.nix ]; };
  perSystem = { system, pkgs, ... }: lib.optionalAttrs (system == "x86_64-linux") {
    packages = (import ../lib/tabs9u/installer.nix { inherit pkgs host images; }) // {
      tabs9u-kernel = host.boot.kernelPackages.kernel;
      tabs9u-images = images;
    };
    checks.tabs9u-images = pkgs.runCommand "check-tabs9u-images" {} ''
      . ${../lib/tabs9u/boot-set.sh}
      cd ${images}
      sha256sum -c SHA256SUMS
      test "$parts" = 'boot init_boot vendor_boot dtbo'
      for part in $parts; do test $(stat -c%s "$part.img") = "$(size "$part")"; done
      for part in vbmeta userdata linuxroot abl recovery super ../boot; do
        if size "$part"; then exit 1; fi
      done
      touch "$out"
    '';
  };
}
