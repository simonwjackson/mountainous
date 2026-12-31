# linux-perpetua for the SM-X910: perpetua/v7.4 with the pull requests for the
# tablet and what only daisen uses, one branch of Simon's fork
# (docs/tabs9u-perpetua.md). Runs on x86_64 like ./kernel.nix.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  src = inputs.gts9u-perpetua;
  makefile = builtins.readFile "${src}/Makefile";
  field = name: lib.head (builtins.match ".*\n${name} =[ ]*([^\n]*)\n.*" makefile);
  version = "${field "VERSION"}.${field "PATCHLEVEL"}.${field "SUBLEVEL"}${field "EXTRAVERSION"}";
  modDirVersion = "${version}-perpetua-gts9uwifi";
  # The tree of the pull request. daisen's own includes it, and the one with the video
  # decoder includes that.
  dtbName = "qcom/sm8550-samsung-gts9uwifi";
  # In the order of devices/config, then ./perpetua/kernel.config.
  fragments = "arch/arm64/configs/{mobile,qcom,sm8550}.config devices/gts9uwifi/kernel.config daisen.config";
  llvm = pkgs.llvmPackages;
  # What NixOS and Korri read about the configuration, without a kernel build
  # during evaluation: sysctl.nix (the ASLR limits) and Korri's host module (LSM).
  # checkTree compares it with the configuration of the finished kernel.
  configfile = builtins.toFile "tabs9u-perpetua-facts.config" ''
    CONFIG_MODULES=y
    CONFIG_SECURITY_LANDLOCK=y
    CONFIG_IP_NF_MATCH_RPFILTER=m
    CONFIG_LSM="landlock,yama,bpf"
    CONFIG_ARCH_MMAP_RND_BITS_MAX=33
    CONFIG_ARCH_MMAP_RND_COMPAT_BITS_MAX=16
  '';
  # What the build itself insists on. A new fact above must not rebuild the kernel.
  required = builtins.toFile "tabs9u-perpetua.config" ''
    CONFIG_MODULES=y
    CONFIG_SECURITY_LANDLOCK=y
    CONFIG_IP_NF_MATCH_RPFILTER=m
    CONFIG_LSM="landlock,yama,bpf"
  '';
in
(pkgs.linuxManualConfig {
  inherit version modDirVersion src;
  configfile = required;
  config = {
    CONFIG_MODULES = "y";
    CONFIG_SECURITY_LANDLOCK = "y";
    CONFIG_IP_NF_MATCH_RPFILTER = "m";
    CONFIG_LSM = "landlock,yama,bpf";
  };
  # The build host. The output is arm64 (ARCH=arm64 below).
  extraMeta.platforms = [ "x86_64-linux" ];
}).overrideAttrs (finalAttrs: old: {
  pname = "linux-perpetua-gts9uwifi";
  # The same kernel with another built-in tree, and the modules of out:
  # irisTree has the video decoder, prTree is the pull request's tree alone.
  outputs = [ "out" "dev" "irisTree" "prTree" ];
  phases = [ "buildPhase" ];
  nativeBuildInputs = with pkgs; [
    llvm.clang llvm.lld llvm.llvm python3 bc bison flex perl
    openssl pkg-config kmod zstd rsync dtc
  ];
  buildInputs = with pkgs; [ openssl elfutils zlib ];
  dontStrip = true;
  buildPhase = ''
    export HOSTLDFLAGS="-Wl,-rpath,${lib.getLib pkgs.openssl}/lib"
    export KBUILD_BUILD_USER=nixos KBUILD_BUILD_HOST=daisen KBUILD_BUILD_VERSION=1
    export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@$SOURCE_DATE_EPOCH")"
    cp -r ${src} linux
    chmod -R u+w linux
    patch -d linux -p1 --fuzz=0 < ${./perpetua/qcomtee-cache.patch}
    cp ${./perpetua/kernel.config} linux/daisen.config
    patchShebangs linux/scripts linux/devices
    obj=$PWD/build
    mkdir "$obj"
    kmake() {
      make -C linux O="$obj" ARCH=arm64 LLVM=1 CC=${llvm.clang-unwrapped}/bin/clang \
        HOSTCC=${llvm.clang}/bin/clang HOSTLDFLAGS="$HOSTLDFLAGS" -j"$NIX_BUILD_CORES" "$@"
    }

    (cd linux && scripts/kconfig/merge_config.sh -m -O "$obj" arch/arm64/configs/defconfig ${fragments})
    kmake olddefconfig
    grep -qx "CONFIG_QCOMTEE=m" "$obj/.config"
    # As devices/config: stop when Kconfig drops a value of a fragment.
    (cd linux && cat ${fragments}) |
      sed -n 's/^# \(CONFIG_[A-Za-z0-9_]*\) is not set$/\1=n/p; /^CONFIG_/p' |
      awk -F= '{ last[$1] = $0 } END { for (k in last) print last[k] }' |
      while IFS='=' read -r k v; do
        if [ "$v" = n ]; then
          if grep -q "^$k=" "$obj/.config"; then echo "$k is not n"; fi
        elif ! grep -Fxq "$k=$v" "$obj/.config"; then
          echo "$k is not $v"
        fi
      done > dropped
    if [ -s dropped ]; then cat dropped; exit 1; fi
    if grep -Fxv -f "$obj/.config" ${required}; then echo "not in the resolved configuration"; exit 1; fi
    # The initramfs has no modules. A driver of the root filesystem, the panel,
    # USB or the buttons that becomes a module stops the boot.
    for sym in ARM64_FDT_HANDOFF BOOT_CONFIG BLK_DEV_INITRD RD_LZ4 DEVTMPFS EXT4_FS EFI_PARTITION \
      BLK_DEV_SD SCSI_UFS_QCOM PHY_QCOM_QMP_UFS SM_GCC_8550 SM_TCSRCC_8550 PINCTRL_SM8550 QCOM_PDC \
      QCOM_RPMH QCOM_COMMAND_DB QCOM_CLK_RPMH QCOM_RPMHPD REGULATOR_QCOM_RPMH REGULATOR_FIXED_VOLTAGE \
      INTERCONNECT_QCOM_SM8550 ARM_SMMU QCOM_SCM SPMI_MSM_PMIC_ARB MFD_SPMI_PMIC PINCTRL_QCOM_SPMI_PMIC \
      DRM_MSM DRM_MSM_DSI DRM_MSM_DPU SM_DISPCC_8550 SM_GPUCC_8550 DRM_PANEL_SAMSUNG_ANA38407 \
      PM_SLEEP_DEBUG I2C_QCOM_GENI QCOM_GPI_DMA PHY_NXP_PTN3222 PHY_SNPS_EUSB2 PHY_QCOM_QMP_COMBO \
      USB_DWC3_QCOM USB_GADGET USB_CONFIGFS_ECM TYPEC_SM5714 TYPEC_MUX_PS5169 \
      CHARGER_SM5714 CHARGER_SM5440 QCOM_SPMI_ADC5_GEN3 KEYBOARD_GPIO \
      INPUT_PM8941_PWRKEY POWER_RESET_QCOM_PON SAMSUNG_GTS9UWIFI_SEC_LOG TOUCHSCREEN_GOODIX_BERLIN_I2C \
      TOUCHSCREEN_SAMSUNG_WACOM_W90XX TYPEC_MUX_GPIO_SBU; do
      grep -qx "CONFIG_$sym=y" "$obj/.config" || { echo "not built in: $sym"; exit 1; }
    done

    kmake Image Image.gz ${dtbName}{,-daisen,-daisen-iris}.dtb modules
    # arm64 Image magic at byte 56: a build for the wrong machine stops here.
    test "$(dd if="$obj/arch/arm64/boot/Image" bs=1 skip=56 count=4 status=none | tr -d '\0')" = ARMd
    kmake modules_install INSTALL_MOD_PATH="$out" INSTALL_MOD_STRIP=1 DEPMOD=true
    mods=$out/lib/modules/${modDirVersion}
    test -d "$mods"
    rm -f "$mods"/{source,build}
    depmod -b "$out" ${modDirVersion}
    mkdir -p "$out/dtbs/qcom" "$dev"
    cp "$obj"/arch/arm64/boot/{Image,Image.gz} "$out/"
    cp "$obj/arch/arm64/boot/dts/${dtbName}-daisen.dtb" "$out/dtbs/qcom/"
    cp "$obj/.config" "$out/config"
    cp "$obj/System.map" "$out/"

    # Only the tree in the kernel changes, so this links again and compiles little.
    variant() { # $1 = output, $2 = tree
      linux/scripts/config --file "$obj/.config" --set-str BUILTIN_DTB_NAME "$2"
      kmake Image.gz
      diff "$out/config" "$obj/.config" > config-diff || true
      test "$(grep -c '^[<>]' config-diff)" = 2
      mkdir -p "$1"
      cp "$obj/arch/arm64/boot/Image.gz" "$1/"
      cp "$obj/.config" "$1/config"
      cp "$obj/arch/arm64/boot/dts/$2.dtb" "$1/tree.dtb"
    }
    variant "$irisTree" ${dtbName}-daisen-iris
    variant "$prTree" ${dtbName}
  '';
  passthru = old.passthru or { } // (let
    tree = "${finalAttrs.finalPackage}/dtbs/${dtbName}-daisen.dtb";
    # Shell code that compares TREE with BASE and runs the kernel's handoff on
    # this host. $1 = the DTB that ABL gets in vendor_boot.
    check = { base, tree, differences }: pkgs.writeShellScript "tabs9u-check-tree" ''
      set -euo pipefail
      export PATH=${lib.makeBinPath (with pkgs; [ bash coreutils dtc gnugrep gnused python3 stdenv.cc ])}
      if grep -Fxv -f ${finalAttrs.finalPackage}/config ${configfile}; then echo "the kernel has another value"; exit 1; fi
      python3 ${./perpetua/compare-dtb.py} "${base}" "${tree}" ${differences} | tail -1
      HANDOFF=${src}/devices/handoff/test HOSTCC=cc bash ${./perpetua/check-handoff.sh} "${tree}" "$1"
    '';
  in {
    inherit configfile;
    checkTree = check { base = "$1"; inherit tree; differences = ./perpetua/differences.txt; };
    checkIrisTree = check {
      base = tree;
      tree = "${finalAttrs.finalPackage.irisTree}/tree.dtb";
      differences = builtins.toFile "iris-differences.txt" ''
        /soc@0/video-codec@aa00000:status | The video decoder is on.
        /soc@0/video-codec@aa00000:firmware-name | Samsung's file, from the tablet's own vendor partition.
      '';
    };
    # The nodes that daisen's tree adds may be missing. It includes this one, so the
    # check of daisen's tree has seen every voltage. $2 = the command line for ABL.
    checkPrTree = pkgs.writeShellScript "tabs9u-check-pr-tree" ''
      set -euo pipefail
      export PATH=${lib.makeBinPath (with pkgs; [ bash coreutils dtc gnugrep gnused stdenv.cc ])}
      HANDOFF=${src}/devices/handoff/test HOSTCC=cc bash ${./perpetua/check-handoff.sh} \
        ${finalAttrs.finalPackage.prTree}/tree.dtb "$1" "$2"
    '';
  });
})
