# One patch per topic, in this order. To drop one, remove its line in `patches`:
# - gts6lwifi: the board port (below).
# - ps-hold: power off and restart after the devices have shut down.
# - speaker-clock: the speaker bit clock, one device tree property. Measured on
#   the tablet on 2026-12-31: clean in all paths.
# - ufs-phy-g4: Samsung's receive values for the flash link. Compile tested;
#   that they cure the link errors is inferred, not proven.
# - touch-events: no finger is lost with two fingers down. Checked against
#   4178 recorded scans; pinch and taps work on the tablet (2027-01-01).
# Waiting for the next kernel build, not in `patches` yet:
# - iris-start.patch: a decoder firmware that crashed as it started counts as
#   failed, and the block is off before the next start. Not compiled.
#
# gts6lwifi.patch is the net diff of the local port, including devices/check:
# 75caa529bfc2369362f183344b711a365db77f79..f3c237814d47fed06172d152f579ef8fef66042f
{ pkgs, inputs, korriGuest }:
let
  inherit (pkgs) llvmPackages;
  version = "7.4.0";
  # The pull request's tree, bf3d33bc3, and nothing of ours.
  patches = [
    ./upstream-test/tree.patch
  ];
  # By content: a Korri pin that moves must not compile the kernel again.
  product = builtins.toFile "korri.config" (
    builtins.readFile "${korriGuest}/nix/devices/tabs6/kernel/config/korri.config"
  );
  # As on daisen, let NixOS evaluate without compiling Kconfig. Check every
  # advertised fact against the actual configuration before compiling Image.
  facts = builtins.toFile "rokko-kernel.config" ''
    CONFIG_MODULES=y
    CONFIG_SECURITY_LANDLOCK=y
    CONFIG_IP_NF_MATCH_RPFILTER=m
    CONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,ipe,bpf"
    CONFIG_ARCH_MMAP_RND_BITS_MAX=33
    CONFIG_ARCH_MMAP_RND_COMPAT_BITS_MAX=16
    CONFIG_QCOM_WDT=y
    CONFIG_EFI_STUB=y
    CONFIG_BLK_DEV_SD=y
    CONFIG_SCSI_UFS_QCOM=y
    CONFIG_EXT4_FS=y
  '';
in
(pkgs.linuxManualConfig {
  inherit version;
  modDirVersion = version;
  src = inputs.gts6-perpetua;
  configfile = facts;
  config = {
    CONFIG_MODULES = "y";
    CONFIG_SECURITY_LANDLOCK = "y";
    CONFIG_IP_NF_MATCH_RPFILTER = "m";
    CONFIG_LSM = "landlock,lockdown,yama,loadpin,safesetid,ipe,bpf";
  };
  extraMeta.platforms = [ "x86_64-linux" ];
}).overrideAttrs (old: {
  pname = "linux-perpetua-gts6lwifi";
  outputs = [ "out" "dev" ];
  phases = [ "buildPhase" ];
  nativeBuildInputs = with pkgs; [
    llvmPackages.clang llvmPackages.lld llvmPackages.llvm python3 bc bison flex perl
    openssl pkg-config kmod zstd rsync dtc gitMinimal pahole
  ];
  buildInputs = with pkgs; [ openssl elfutils zlib ];
  dontStrip = true;
  buildPhase = ''
    set -eo pipefail
    export ARCH=arm64 LLVM=1 LOCALVERSION=
    export HOSTLDFLAGS="-Wl,-rpath,${pkgs.lib.getLib pkgs.openssl}/lib"
    export KBUILD_BUILD_USER=nixos KBUILD_BUILD_HOST=rokko KBUILD_BUILD_VERSION=1
    export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@$SOURCE_DATE_EPOCH")"
    export MAKEFLAGS="HOSTCC=gcc HOSTCXX=g++ CC=${llvmPackages.clang-unwrapped}/bin/clang"
    obj=$PWD/build
    mkdir "$obj"
    cp -r ${inputs.gts6-perpetua} linux
    chmod -R u+w linux
    cd linux
    for patch in ${pkgs.lib.concatMapStringsSep " " (patch: "${patch}") patches}; do
      git apply --whitespace=nowarn "$patch"
    done
    # An empty patch applies without a word.
    grep -q halt-status-hidden drivers/clk/qcom/gcc-sm8150.c
    patchShebangs scripts devices
    # The port already folds the product fragment into the board config.
    # Verify the pinned Korri fragment too, including disabled symbols.
    devices/config gts6lwifi "$obj"
    scripts/kconfig/merge_config.sh -Q -O "$obj" "$obj/.config" ${./upstream-test/extra.config}
    grep -E '^(CONFIG_|# CONFIG_.* is not set$)' ${product} |
      grep -vE '^CONFIG_(VIDEO_QCOM_IRIS|TYPEC_S2MM005_READ_ONLY)=' > "$obj/product.config"
    if grep -Fxv -f "$obj/.config" ${facts} "$obj/product.config"; then
      echo 'missing kernel or product configuration' >&2
      exit 1
    fi
    # -@: the overlay of the thermistors refers to labels.
    export DTC_FLAGS=-@
    kmake() { make O="$obj" -j"$NIX_BUILD_CORES" "$@"; }
    test "$(kmake -s kernelrelease)" = ${version}
    kmake Image qcom/sm8150-samsung-gts6lwifi.dtb modules
    # The extra configuration turns BTF and sched_ext off, which the tree asks for.
    devices/check gts6lwifi "$obj" > check.log || true
    cat check.log
    grep -q '^ok ' check.log
    if grep '^FAIL' check.log | grep -vF 'OBJDIR/.config holds every fragment value'; then exit 1; fi
    kmake modules_install INSTALL_MOD_PATH="$out" INSTALL_MOD_STRIP=1 DEPMOD=true
    mods=$out/lib/modules/${version}
    rm -f "$mods"/{source,build}
    depmod -b "$out" ${version}
    mkdir -p "$out/dtbs/qcom" "$dev"
    cp "$obj/arch/arm64/boot/Image" "$obj/System.map" "$out/"
    cp "$obj/arch/arm64/boot/dts/qcom/sm8150-samsung-gts6lwifi.dtb" "$out/dtbs/qcom/"
    cp "$obj/.config" "$out/config"
    source ${./check-product.sh}
  '';
  passthru = (old.passthru or { }) // { configfile = facts; };
})
