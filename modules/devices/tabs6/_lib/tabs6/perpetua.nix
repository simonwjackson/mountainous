# One patch per topic, in this order. To drop one, remove its line in `patches`:
# - gts6lwifi: the board port (below).
# - ps-hold: power off and restart after the devices have shut down.
# - speaker-clock: the speaker bit clock, one device tree property. Measured on
#   the tablet on 2026-12-31: clean in all paths.
# - ufs-phy-g4: Samsung's receive values for the flash link. Compile tested;
#   that they cure the link errors is inferred, not proven.
# - touch-events: no finger is lost with two fingers down. Works on the tablet.
# - touch-palm: a resting hand is no finger. Checked against recordings.
# - charger: the thermistors, a temperature on the gauge, and the driver
#   sm5705_charger, which stays unloaded (charger/swap.nix).
# - interconnect-sync: bandwidth votes for what had none, and the boot parameter
#   qnoc_sm8150.drop_boot_votes=1, which ends the votes of the boot firmware.
#   Without it they stay, as before.
# - iris-start: a decoder firmware that crashed as it started counts as failed,
#   and the block is off before the next start. Not in `patches`: iris-idle.patch,
#   the decoder is off while nobody uses it, in a driver module of its own
#   (iris-module.nix).
# - vibration: the coin motor on PM8150L L7, in place of a DA7280 that the
#   tablet does not have. A module.
# - s-pen: the Wacom W9021 on I2C SE14. A module.
# All but touch-palm of these are compile tested only.
#
# gts6lwifi.patch is the net diff of the local port, including devices/check:
# 75caa529bfc2369362f183344b711a365db77f79..f3c237814d47fed06172d152f579ef8fef66042f
{ pkgs, inputs, korriGuest }:
let
  inherit (pkgs) llvmPackages;
  version = "7.4.0";
  patches = [
    ./gts6lwifi.patch
    ./ps-hold.patch
    ./speaker-clock.patch
    ./ufs-phy-g4.patch
    ./touch-events.patch
    ./touch-palm.patch
    ./charger.patch
    ./interconnect-sync.patch
    ./iris-start.patch
    ./vibration.patch
    ./s-pen.patch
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
    CONFIG_GTS6LWIFI=y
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
    openssl pkg-config kmod zstd rsync dtc gitMinimal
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
    grep -q FTS_READ_ONE_SIZE drivers/input/touchscreen/fts1ba90a.c
    grep -q MT_TOOL_PALM drivers/input/touchscreen/fts1ba90a.c
    for line in CHARGER_SM5705 INPUT_REGULATOR_HAPTIC TOUCHSCREEN_WACOM_W9021; do
      grep -qx "CONFIG_$line=m" devices/gts6lwifi/kernel.config
    done
    grep -q 'IMPORT_NS("IIO_CONSUMER")' drivers/power/supply/sm5705_charger.c
    grep -q drop_boot_votes drivers/interconnect/qcom/sm8150.c
    grep -q iris_core_teardown drivers/media/platform/qcom/iris/gts6lwifi/iris_core.c
    patchShebangs scripts devices
    # The port already folds the product fragment into the board config.
    # Verify the pinned Korri fragment too, including disabled symbols.
    devices/config gts6lwifi "$obj"
    grep -E '^(CONFIG_|# CONFIG_.* is not set$)' ${product} > "$obj/product.config"
    if grep -Fxv -f "$obj/.config" ${facts} "$obj/product.config"; then
      echo 'missing kernel or product configuration' >&2
      exit 1
    fi
    kmake() { make O="$obj" -j"$NIX_BUILD_CORES" "$@"; }
    test "$(kmake -s kernelrelease)" = ${version}
    kmake Image qcom/sm8150-samsung-gts6lwifi.dtb modules
    devices/check gts6lwifi "$obj"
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
