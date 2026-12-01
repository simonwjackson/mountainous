# CANOE-BDS 7.0.11 (1vivy/gbl_root_canoe ae950bb) as BDS.efi for the NX809J
# efisp partition, with two patches:
#
#   canoe-big-console.patch   the port's large boot-menu font
#                             (nx809j-mainline uefi/canoe/, used unchanged)
#   canoe-esp-boot-root.patch ours: the boot root is the GPT partition named
#                             `esp` (FAT32), not persist/efisp.fat; persist is
#                             never mounted, read or exported (README.md)
#
# The build is uefi/canoe/build-bds.sh of the port: Canoe's
# submodules/uefi/Makefile `build` recipe with its host fixes (warnings that
# newer clang raises in BaseTools and the firmware code), here with nixpkgs'
# LLVM instead of /usr/bin. Canoe's host test harness runs first.
{
  lib,
  stdenv,
  llvmPackages,
  python3,
  libuuid,
  which,
  e2fsprogs,
  dosfstools,
  mtools,
  symlinkJoin,
  sources,
}:
let
  # tools_def.txt CLANG35: ENV(CLANG35_BIN){clang,llvm-ar,llvm-objcopy,ld.lld}.
  # The unwrapped clang: the firmware is freestanding (-target aarch64-linux-gnu).
  clangBin = symlinkJoin {
    name = "canoe-clang35-bin";
    paths = [
      llvmPackages.clang-unwrapped
      llvmPackages.bintools-unwrapped
    ];
  };
  python = python3.withPackages (ps: [ ps.setuptools ]);
in
stdenv.mkDerivation {
  pname = "canoe-bds-nx809j";
  version = "7.0.11";
  src = sources.canoe;
  patches = [
    "${sources.port}/uefi/canoe/canoe-big-console.patch"
    ./canoe-esp-boot-root.patch
  ];

  nativeBuildInputs = [
    python
    llvmPackages.clang
    llvmPackages.bintools
    libuuid
    which
    e2fsprogs
    dosfstools
    mtools
  ];
  buildInputs = [ libuuid ];

  dontConfigure = true;
  # Firmware code: no hardening flags from the wrapper reach it (the unwrapped
  # clang builds it), and the host tools are Canoe's own.
  hardeningDisable = [ "all" ];

  buildPhase = ''
    runHook preBuild
    patchShebangs submodules/uefi
    export PYTHON_COMMAND=${python}/bin/python3
    # build-bds.sh: newer clang warns in BaseTools (Elf64Convert.c) and in the
    # firmware code.
    export EXTRA_OPTFLAGS=-Wno-error
    HOST_WARNINGS="-Wno-unknown-warning-option -Wno-unused-but-set-global"

    # Canoe's host harness, including the esp boot-root container contract.
    # (test_ext4_checksums loads libext2fs through ctypes)
    LD_LIBRARY_PATH=${lib.getLib e2fsprogs}/lib make -C submodules/uefi/tests test CC=gcc

    cd submodules/uefi
    cp -r Conf edk2/
    sed -i "s/^\(DEFINE CLANG35_WARNING_OVERRIDES *=.*\)/\1 $HOST_WARNINGS/" edk2/Conf/tools_def.txt
    $PYTHON_COMMAND embed_variant.py blobs/canoe-usbmsd.efi \
      edk2/QcomModulePkg/Application/LinuxLoader/Generated/CanoeMsdVariantData.c
    $PYTHON_COMMAND embed_variant.py blobs/canoe-managed-msd.efi \
      edk2/QcomModulePkg/Application/LinuxLoader/Generated/CanoeManagedMsdVariantData.c CanoeManagedMsd
    rm -rf edk2/Build/RELEASE_CLANG35
    (
      cd edk2
      set +u
      set --  # edksetup.sh reads the positional parameters
      . ./edksetup.sh
      # SHELL: the edk2 makefile names /bin/bash.
      make SHELL=${stdenv.shell} BOARD_BOOTLOADER_PRODUCT_NAME=canoe CANOE_VERSION=7.0.11 \
        TARGET_ARCHITECTURE=AARCH64 TARGET=RELEASE \
        CLANG_BIN=${clangBin}/bin/ CLANG_PREFIX=aarch64-linux-gnu- VERIFIED_BOOT_ENABLED=1 \
        VERIFIED_BOOT_LE=0 AB_RETRYCOUNT_DISABLE=0 TARGET_BOARD_TYPE_AUTO=0 \
        BUILD_USES_RECOVERY_AS_BOOT=0 DISABLE_PARALLEL_DOWNLOAD_FLASH=0 PVMFW_BCC_ENABLED=-DPVMFW_BCC \
        REMOVE_CARVEOUT_REGION=1 QSPA_BOOTCONFIG_ENABLE=1 USER_BUILD_VARIANT=0 TEST_ADAPTER=1 \
        PREBUILT_HOST_TOOLS="BUILD_CC=clang BUILD_CXX=clang++ LDPATH=-fuse-ld=lld BUILD_AR=llvm-ar"
    )
    test -f edk2/Build/RELEASE_CLANG35/AARCH64/LinuxLoader.efi
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp edk2/Build/RELEASE_CLANG35/AARCH64/LinuxLoader.efi $out/BDS-esp.efi
    # An AArch64 PE application ("MZ", machine 0xaa64).
    [ "$(head -c 2 $out/BDS-esp.efi)" = MZ ]
    pe=$(od -An -tu4 -j60 -N4 $out/BDS-esp.efi | tr -d ' ')
    [ "$(od -An -tx2 -j$((pe + 4)) -N2 $out/BDS-esp.efi | tr -d ' ')" = aa64 ]
    (cd $out && sha256sum BDS-esp.efi > SHA256SUMS)
    runHook postInstall
  '';

  meta = {
    description = "CANOE-BDS 7.0.11 with the NX809J large font and the esp boot root";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
  };
}
