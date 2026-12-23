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
    checks.tabs9u-partitions = pkgs.runCommand "check-tabs9u-partitions" {} ''
      . ${../lib/tabs9u/boot-set.sh}
      test "$parts" = 'boot init_boot vendor_boot dtbo'
      test "$(size boot)" = 100663296
      test "$(size init_boot)" = 8388608
      test "$(size vendor_boot)" = 100663296
      test "$(size dtbo)" = 16777216
      for part in vbmeta userdata linuxroot abl recovery super ../boot; do
        if size "$part"; then exit 1; fi
      done
      for script in ${../lib/tabs9u/init} ${../lib/tabs9u/update-binary} ${../lib/tabs9u/boot-set.sh}; do
        bash -n "$script"
      done
      for target in userdata linuxroot; do
        sed "s/@TARGET@/$target/" ${../lib/tabs9u/update-binary} > updater
        echo 'echo SM-X916' > getprop
        chmod +x getprop
        if PATH=$PWD:$PATH bash -ex updater 3 1 /tmp/invalid >output 2>trace; then exit 1; fi
        grep -F "ERASE $target " output
        grep -F SM-X916 trace
        if grep -F 'dd of=' trace; then exit 1; fi
      done
      touch "$out"
    '';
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
