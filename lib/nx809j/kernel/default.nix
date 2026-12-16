# Mainline Linux for the Nubia RedMagic 11 Pro (NX809J, SM8850 "Kaanapali"),
# cross-compiled on the x86_64 build host with LLVM, as the port builds it.
#
# Source: Reixo0/linux branch nx809j (linux-next 20261022 with the port's
# patches/ applied), see ../sources.nix. Config: arm64 `defconfig`, then the
# port's configs/nx809j.config merged with merge_config.sh -m, then
# olddefconfig: scripts/build.sh `config` in Reixo0/nx809j-mainline.
#
# One difference from scripts/build.sh: it builds the bring-up initramfs
# into the kernel (CONFIG_INITRAMFS_SOURCE, scripts/mkinitramfs.sh). That
# initramfs is a busybox shell for first boots; NixOS brings its own boot
# path, so the kernel here has none built in.
#
# Outputs:
#   kernel        linuxManualConfig derivation: out has Image (EFI stub),
#                 dtbs/qcom/kaanapali-nubia-nx809j.dtb, config, System.map;
#                 the modules output has lib/modules/<version>. For NixOS:
#                   boot.kernelPackages = pkgs.linuxPackagesFor kernel;
#   kernelConfig  the resolved .config.
#   dtbName       qcom/kaanapali-nubia-nx809j (relative to dtbs/).
{
  cross,
  sources,
}:
let
  inherit (cross) lib;
  # Native x86_64 LLVM: clang and lld are cross-capable by themselves, and
  # the host tools (fixdep, ...) need a clang that targets the build host.
  buildLlvm = cross.pkgsBuildBuild.llvmPackages;

  # Makefile of the pinned commit: 7.3.0; localversion-next: -next-20261022;
  # nx809j.config: CONFIG_LOCALVERSION="-nx809j", LOCALVERSION_AUTO off.
  version = "7.3.0-next-20261022";
  modDirVersion = "${version}-nx809j";
  dtbName = "qcom/kaanapali-nubia-nx809j";
  fragment = "${sources.port}/configs/nx809j.config";
  # asama's own additions, merged after the port's (./asama.config).
  asamaFragment = ./asama.config;

  # On top of the port's already-patched tree. The Gen4 ADC v2 series is
  # 0001–0007, then local fixes/bindings, PMIC and board wiring; 0012 is
  # the heat policy (docs/decisions/asama-heat.md), 0013 the 60 Hz mode
  # of the dock's monitor, 0014 the panel's wake from the always-on picture.
  # 0015–0016: Neil Armstrong's Iris gen2 encoder fixes (linux-media,
  # 2026-11-25, v2). Without 0015 the VPU4x encoder never sets
  # V4L2_BUF_FLAG_KEYFRAME (it does not subscribe to HFI_PROP_PICTURE_TYPE);
  # without 0016 S_PARM on OUTPUT sets only the operating rate, and rate
  # control keeps its default frame rate. The tablet monitor needs both
  # (../system/tablet-monitor.nix). 0017: the camera sensors that share a
  # CCI bus hold it while they power up or down; without it the front
  # camera's probe timed out at boot, when the auxiliary camera on the same
  # bus probed at once, and CAMSS offered no camera.
  # 0018–0020: the dock's DisplayPort hotplug (docs/asama.md, "Dock and
  # DisplayPort"). 0018 and 0019 are drm/msm upstream (msm-next, in
  # next-20261215): 190629f1cdcd skips the link teardown after a failed
  # enable (with the link clocks off it reset the SoC: the reset on undock),
  # 316f1496d730 skips sink requests while the link clocks are off. 0020 is
  # ours, not upstream: set the dock's LTTPR (retimer) up again right before
  # link training, and train through it in transparent mode when training
  # its own PHY fails, as i915 does.
  # 0021: the CDSP (the NPU) boots. The port's own patches/0326 (Reixo0,
  # 2026-12-05), byte-identical; our port pin predates it. It is the
  # status line only, as linux-perpetua's #116 is for its board
  # (../system/npu.nix, docs/asama.md, "NPU").
  # 0022–0025: the port's kernel after our pin (Reixo0/linux nx809j
  # 29c3dcfb1, 5cfebec48, 095b54e10, c96958edb, 2026-12-12/13), in its
  # order. At an s2idle resume the CESTA D0 vote for the Wi-Fi PCIe link is
  # sometimes never served (SM at pc 0x20, CRM switch pending): genpd
  # resume fails with -110 and ath12k stays dead, a driver reload included,
  # until a reboot. 0025 restarts the SM and votes again; 0022–0024 give the
  # CRM switch more time and wait for it to settle around resume
  # (docs/asama.md, "Wi-Fi dead after sleep").
  asamaPatches = [
    ./patches/0001-gen4-channel-binding.patch
    ./patches/0002-adc-hardware-enums.patch
    ./patches/0003-gen4-adc.patch
    ./patches/0004-gen4-adc-tm.patch
    ./patches/0005-adc-virtual-channels.patch
    ./patches/0006-gen4-master-binding.patch
    ./patches/0007-gen4-master-adc.patch
    ./patches/0008-gen4-clamp-resistance.patch
    ./patches/0009-adc-sdam-interrupt-names.patch
    ./patches/0010-pmk8850-adc.patch
    ./patches/0011-nx809j-thermistors.patch
    ./patches/0012-nx809j-heat-policy.patch
    ./patches/0013-edid-em160tp-a-60hz.patch
    ./patches/0014-rm692h5-idle-exit.patch
    ./patches/0015-iris-gen2-encoder-picture-type.patch
    ./patches/0016-iris-venc-frame-rate.patch
    ./patches/0017-nx809j-sensors-bus-lock.patch
    ./patches/0018-msm-dp-failed-enable-teardown.patch
    ./patches/0019-msm-dp-sink-request-clocks-off.patch
    ./patches/0020-msm-dp-lttpr-reinit-fallback.patch
    ./patches/0021-nx809j-cdsp.patch
    ./patches/0022-crm-late-pcie-switch.patch
    ./patches/0023-pcie-cesta-d0-settle.patch
    ./patches/0024-pcie-cesta-pc0e-release.patch
    ./patches/0025-pcie-cesta-unstick-d0.patch
  ];

  # scripts/build.sh runs `make ARCH=arm64 LLVM=1`: clang, ld.lld and the
  # llvm binutils for the target, clang for the host tools. nixpkgs' kernel
  # builder passes CC, LD, AR, ... from the cross stdenv (GNU); the same
  # variables given later on the make command line override them.
  llvmMakeFlags = [
    "LLVM=1"
    "CC=${buildLlvm.clang-unwrapped}/bin/clang"
    "LD=${buildLlvm.bintools-unwrapped}/bin/ld.lld"
    "AR=${buildLlvm.bintools-unwrapped}/bin/llvm-ar"
    "NM=${buildLlvm.bintools-unwrapped}/bin/llvm-nm"
    "STRIP=${buildLlvm.bintools-unwrapped}/bin/llvm-strip"
    "OBJCOPY=${buildLlvm.bintools-unwrapped}/bin/llvm-objcopy"
    "OBJDUMP=${buildLlvm.bintools-unwrapped}/bin/llvm-objdump"
    "READELF=${buildLlvm.bintools-unwrapped}/bin/llvm-readelf"
    "HOSTCC=${buildLlvm.clang}/bin/clang"
    "HOSTCXX=${buildLlvm.clang}/bin/clang++"
    "HOSTAR=${buildLlvm.bintools-unwrapped}/bin/llvm-ar"
    "HOSTLD=${buildLlvm.bintools}/bin/ld.lld"
  ];
  makeFlags = [ "ARCH=arm64" ] ++ llvmMakeFlags;

  # defconfig + fragment, resolved by the kernel's own Kconfig. The build
  # fails if a fragment line does not survive olddefconfig: build.sh prints
  # "warn: wanted ..." for those; here they stop the build.
  kernelConfig = cross.stdenv.mkDerivation {
    pname = "linux-nx809j-config";
    inherit version;
    src = sources.linux;
    nativeBuildInputs =
      with cross.buildPackages;
      [
        bison
        flex
        perl
        bc
        python3
      ]
      # LLVM=1 links the host tools with -fuse-ld=lld. The wrapped ld.lld, so
      # host tools get the rpath of the libraries they link (libcrypto).
      ++ [ buildLlvm.bintools ];
    __structuredAttrs = true;
    inherit makeFlags;
    dontConfigure = true;
    buildPhase = ''
      runHook preBuild
      patchShebangs scripts
      make "''${makeFlags[@]}" defconfig
      scripts/kconfig/merge_config.sh -m -O . .config ${fragment} ${asamaFragment}
      make "''${makeFlags[@]}" olddefconfig

      # The check of scripts/build.sh `config`: k=n means "is not set".
      fail=0
      while IFS='=' read -r k v; do
        case "$k" in CONFIG_*) ;; *) continue ;; esac
        got=$(grep -E "^$k=|^# $k is not set" .config || echo "$k (absent)")
        if [ "$got" != "$k=$v" ] && ! { [ "$v" = n ] && [ "$got" = "# $k is not set" ]; }; then
          echo "config: wanted $k=$v, got: $got"
          fail=1
        fi
      done < <(cat ${fragment} ${asamaFragment})
      [ "$fail" = 0 ]
      grep -qx 'CONFIG_LOCALVERSION="-nx809j"' .config
      runHook postBuild
    '';
    installPhase = ''
      cp .config $out
    '';
  };

  kernel =
    (cross.linuxManualConfig {
      inherit version modDirVersion;
      src = sources.linux;
      kernelPatches = map (patch: {
        inherit patch;
        name = builtins.baseNameOf patch;
      }) asamaPatches;
      configfile = kernelConfig;
      extraMakeFlags = llvmMakeFlags;
      # Parse the resolved .config so NixOS sees MODULES etc.
      allowImportFromDerivation = true;
      # nixos/modules/system/boot/loader: an EFI-stub Image boots straight
      # from systemd-boot.
      features.efiBootStub = true;
      extraMeta = {
        description = "Linux ${version} (Reixo0/linux nx809j) for the Nubia RedMagic 11 Pro";
        platforms = [ "aarch64-linux" ];
        license = lib.licenses.gpl2Only;
      };
    }).overrideAttrs
      (old: {
        pname = "linux-nx809j";
        nativeBuildInputs = old.nativeBuildInputs ++ [
          cross.buildPackages.dtc
          buildLlvm.bintools
        ];
        postInstall = old.postInstall + ''
          ln -s ${kernelConfig} "$out/config"

          # What the boot chain needs: an arm64 EFI-stub Image, the board DTB
          # that decompiles and names the board, modules installed.
          img="$out/Image"
          [ "$(head -c 2 "$img")" = MZ ] || { echo "Image: no PE MZ header"; exit 1; }
          [ "$(dd if="$img" bs=1 skip=56 count=4 status=none)" = "$(printf 'ARM\x64')" ] \
            || { echo "Image: no arm64 magic"; exit 1; }
          dtb="$out/dtbs/${dtbName}.dtb"
          dtc -I dtb -O dts -o /dev/null "$dtb" || { echo "dtb: does not decompile"; exit 1; }
          # patches/0003: compatible = "nubia,nx809j", "qcom,kaanapali"
          compat="$(fdtget "$dtb" / compatible)"
          [ "$compat" = "nubia,nx809j qcom,kaanapali" ] || { echo "dtb: compatible is '$compat'"; exit 1; }
          source ${./check-thermal-dtb.sh}
          # patches/0021: the CDSP boots
          [ "$(fdtget "$dtb" /soc@0/remoteproc@26300000 status)" = okay ] \
            || { echo "dtb: CDSP not enabled"; exit 1; }
          [ -d "$modules/lib/modules/${modDirVersion}/kernel" ] || { echo "no modules installed"; exit 1; }
          # built with clang (LLVM=1), not the cross gcc
          grep -q '^CONFIG_CC_IS_CLANG=y' ${kernelConfig} || { echo "config: not a clang build"; exit 1; }
        '';
        passthru = (old.passthru or { }) // {
          inherit dtbName;
        };
      });
in
{
  inherit kernel kernelConfig dtbName;
}
