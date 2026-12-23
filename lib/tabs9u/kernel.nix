{ pkgs, inputs }:
let
  version = "7.2.9";
  port = inputs.gts9u;
  configfile = builtins.toFile "tabs9u.config" (builtins.replaceStrings
    [ "# CONFIG_SECURITY_LANDLOCK is not set" ] [ "CONFIG_SECURITY_LANDLOCK=y" ]
    (builtins.readFile "${port}/kernel/config/config-mainline.aarch64"));
  llvm = pkgs.llvmPackages;
in
(pkgs.linuxManualConfig {
  inherit version;
  src = inputs.gts9u-linux;
  modDirVersion = version;
  inherit configfile;
  config = {
    CONFIG_MODULES = "y";
    CONFIG_SECURITY_LANDLOCK = "y";
    CONFIG_LSM = "landlock,lockdown,yama,loadpin,safesetid,apparmor,bpf";
    CONFIG_IP_NF_MATCH_RPFILTER = "m";
  };
  # The build host. The output is arm64 (ARCH=arm64 below).
  extraMeta.platforms = [ "x86_64-linux" ];
}).overrideAttrs (_: {
  pname = "linux-gts9uwifi";
  outputs = [ "out" "dev" ];
  phases = [ "buildPhase" ];
  nativeBuildInputs = with pkgs; [
    llvm.clang llvm.lld llvm.llvm gitMinimal python3 bc bison flex perl
    openssl pkg-config kmod zstd rsync dtc
  ];
  buildInputs = with pkgs; [ openssl elfutils zlib ];
  dontStrip = true;
  buildPhase = ''
    # Kbuild runs extract-cert and sign-file before Nix fixes up the output.
    export HOSTLDFLAGS="-Wl,-rpath,${pkgs.lib.getLib pkgs.openssl}/lib"
    export CC=${llvm.clang-unwrapped}/bin/clang HOSTCC=clang
    export UBUNTU_WORKDIR=$PWD/work KERNEL_WORKTREE=$PWD/linux
    export KERNEL_SRC=$KERNEL_WORKTREE LOCALVERSION=""
    cp -r ${inputs.gts9u-linux} linux
    chmod -R u+w linux
    mkdir linux/.git
    ln -s ${port}/{kernel,packaging} .
    cp -r ${port}/scripts scripts; chmod -R u+w scripts
    # Use the release preparation through olddefconfig and its fragment
    # assertions. Replace git show of the bootable DTS with the same pin.
    sed -e '/^git -C "\$repo" show /,+2c cp ${inputs.gts9u-base}/kernel/dts/sm8550-samsung-gts9uwifi.dts "$board_dts"' \
        -e '/^make .* -j/,$d' ${port}/scripts/build-mainline-kernel.sh > scripts/prepare
    sed -i 's|"$cfg/config-mainline.aarch64"|${configfile}|g' scripts/prepare
    patchShebangs linux/scripts scripts
    bash scripts/prepare
    obj=$UBUNTU_WORKDIR/build/linux-gts9uwifi
    linux/scripts/config --file "$obj/.config" -e BOOT_CONFIG -e MODULE_SIG_ALL -e PM_DEBUG -e PM_SLEEP_DEBUG \
      -e SECURITY_LANDLOCK -m IP_NF_RAW -m IP6_NF_RAW -m IP_NF_MATCH_RPFILTER -m IP6_NF_MATCH_RPFILTER \
      -m NETFILTER_XT_MATCH_PKTTYPE -e TCP_CONG_ADVANCED -m TCP_CONG_BBR \
      -e DEVTMPFS_MOUNT -e USB_CONFIGFS_ECM -d DEBUG_INFO_BTF -e DEBUG_INFO_NONE
    kmake() { make -C linux O="$obj" ARCH=arm64 LLVM=1 CC="$CC" HOSTCC="${llvm.clang}/bin/clang" HOSTLDFLAGS="$HOSTLDFLAGS" -j"$NIX_BUILD_CORES" "$@"; }
    kmake olddefconfig
    grep -q "^CONFIG_IP_NF_MATCH_RPFILTER=[ym]" "$obj/.config"
    # NixOS's firewall script stops at a match that the kernel lacks, before it
    # connects its chain to INPUT: the host then has no firewall at all.
    # tcp_bbr is in the system's modules-load.d.
    grep -qx "CONFIG_NETFILTER_XT_MATCH_PKTTYPE=m" "$obj/.config"
    grep -qx "CONFIG_TCP_CONG_BBR=m" "$obj/.config"
    grep -qx 'CONFIG_DEFAULT_TCP_CONG="cubic"' "$obj/.config"
    grep -q "^CONFIG_LSM=.*landlock" "$obj/.config"
    for sym in SECURITY_LANDLOCK BOOT_CONFIG BLK_DEV_SD SCSI_UFS_QCOM PHY_QCOM_QMP_UFS EXT4_FS EFI_PARTITION DEVTMPFS_MOUNT MODULE_SIG_ALL PM_SLEEP_DEBUG USB_CONFIGFS_ECM; do
      grep -qx "CONFIG_$sym=y" "$obj/.config" || { echo "not built in: $sym"; exit 1; }
    done
    kmake Image Image.gz qcom/sm8550-samsung-gts9uwifi.dtb modules
    # arm64 Image magic at byte 56: a build for the wrong machine stops here.
    test "$(dd if="$obj/arch/arm64/boot/Image" bs=1 skip=56 count=4 status=none | tr -d '\0')" = ARMd
    kmake modules_install INSTALL_MOD_PATH="$out" INSTALL_MOD_STRIP=1 DEPMOD=true
    mods=$out/lib/modules/${version}
    test -d "$mods"
    rm -f "$mods"/{source,build}
    depmod -b "$out" ${version}
    mkdir -p "$out/dtbs/qcom" "$dev"
    cp "$obj"/arch/arm64/boot/{Image,Image.gz} "$out/"
    cp "$obj/arch/arm64/boot/dts/qcom/sm8550-samsung-gts9uwifi.dtb" "$out/dtbs/qcom/"
    cp "$obj/.config" "$out/config"
    cp "$obj/System.map" "$out/"
  '';
})
