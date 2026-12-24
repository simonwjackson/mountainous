# TEST BRANCH. linux-perpetua from the branch that goes to upstream as a pull request,
# unchanged, with ./perpetua/nixos.config for what this system needs. Nothing of
# ./perpetua/patches is in it.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  # NOT PUSHED 5dfa73e8e6fc331aed74753241ced94bc01c7a87 (5519cee63, log_buf_len=2M, the IPCC mask), the branch
  # draft/gts9uwifi, unpacked with `git archive`.
  src = builtins.fetchTree {
    type = "path";
    path = "/nix/store/64910x6fz1y7wykidyffarp2g52b9h63-source";
    narHash = "sha256-il0HaU8CingW9OGL5iulu42Yv/4h5e8p3mtryPn1Z/w=";
  };
  prebuilt = builtins.fetchTree {
    type = "path";
    path = "/nix/store/n0cy0c0z2vlrbh4gdwrgcyar1hgaiwqn-linux-perpetua-gts9uwifi-prebuilt";
    narHash = "sha256-9OAwNM4jpwvXJwS6cxE2NKUtFREMX9rZergLxeHNs2o=";
  };
  makefile = builtins.readFile "${src}/Makefile";
  field = name: lib.head (builtins.match ".*\n${name} =[ ]*([^\n]*)\n.*" makefile);
  version = "${field "VERSION"}.${field "PATCHLEVEL"}.${field "SUBLEVEL"}${field "EXTRAVERSION"}";
  modDirVersion = "${version}-perpetua-gts9uwifi";
  dtbName = "qcom/sm8550-samsung-gts9uwifi";
  # In the order of devices/config.
  fragments = "arch/arm64/configs/{mobile,qcom,sm8550}.config devices/gts9uwifi/kernel.config nixos.config";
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
  outputs = [ "out" "dev" ];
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
    cp ${./perpetua/nixos.config} linux/nixos.config
    patchShebangs linux/scripts linux/devices
    obj=$PWD/build
    mkdir "$obj"
    kmake() {
      make -C linux O="$obj" ARCH=arm64 LLVM=1 CC=${llvm.clang-unwrapped}/bin/clang \
        HOSTCC=${llvm.clang}/bin/clang HOSTLDFLAGS="$HOSTLDFLAGS" -j"$NIX_BUILD_CORES" "$@"
    }

    (cd linux && scripts/kconfig/merge_config.sh -m -O "$obj" arch/arm64/configs/defconfig ${fragments})
    kmake olddefconfig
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
      CHARGER_SM5714 QCOM_SPMI_ADC5_GEN3 KEYBOARD_GPIO \
      INPUT_PM8941_PWRKEY POWER_RESET_QCOM_PON TOUCHSCREEN_GOODIX_BERLIN_I2C; do
      grep -qx "CONFIG_$sym=y" "$obj/.config" || { echo "not built in: $sym"; exit 1; }
    done

    # --- the full build
    # It ran outside of Nix for this test, with ccache: the same source, options and
    # compiler, and "make Image Image.gz modules". This takes its
    # result when the configuration is the same.
    cp -rT ${prebuilt} "$out"
    chmod -R u+w "$out"
    mkdir -p "$dev"
    # pahole was in the PATH of that build. It has no effect without BTF.
    diff <(grep -v PAHOLE_VERSION "$out/config") <(grep -v PAHOLE_VERSION "$obj/.config")
    test -d "$out/lib/modules/${modDirVersion}"
  '';
  passthru = old.passthru or { } // {
    inherit configfile;
    # Shell code that runs the kernel's handoff on this host. $1 = the DTB that ABL gets
    # in vendor_boot.
    checkTree = pkgs.writeShellScript "tabs9u-check-tree" ''
      set -euo pipefail
      export PATH=${lib.makeBinPath (with pkgs; [ bash coreutils dtc gnugrep gnused stdenv.cc ])}
      if grep -Fxv -f ${finalAttrs.finalPackage}/config ${configfile}; then echo "the kernel has another value"; exit 1; fi
      HANDOFF=${src}/devices/handoff/test HOSTCC=cc bash ${./perpetua/check-handoff.sh} "${finalAttrs.finalPackage}/dtbs/${dtbName}.dtb" "$1"
    '';
  };
})
