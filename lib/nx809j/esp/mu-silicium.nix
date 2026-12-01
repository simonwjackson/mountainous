# Mu-Silicium (UEFI) for the NX809J, in the Nix sandbox.
#
# The steps are the port's: nx809j-mainline uefi/build-mu.sh, which runs
# mu-silicium-nx809j build.sh with
#   UEFI_IMG  the phone's uefi_a (requireFile, ../inputs.nix)
#   DTB       our kernel's kaanapali-nubia-nx809j.dtb
#   MU        Project-Silicium/Mu-Silicium (./mu-silicium-source.nix)
#   PY        python with Mu-Silicium's pip-requirements.txt
#   AVBTOOL   avbtool (android-tools)
# build.sh is followed step by step here instead of run: its EXIT trap
# restores files with `git checkout`, and the sandbox tree has no .git.
#
# Mu's `stuart_update` downloads its external dependencies (NuGet and web
# packages). The sandbox has no network, so the three that the build's
# scopes need are provided here and recorded as installed
# (edk2toolext external_dependency.py: <name>_extdep/extdep_state.yaml):
#   Mu-Basetools  (basetoolsbin_ext_dep.yaml)  BaseTools' C tools, built from
#                 Mu_Basecore/BaseTools/Source/C instead of the prebuilt tarball
#   mu_nasm       (nasm_ext_dep.yaml)          nixpkgs' nasm
#   onecrypto-bin (OneCrypto_ext_dep.json)     the same zip, by its sha256
#
# Outputs: Mu-nx809j.img (boot image with the AVB hash footer, for boot_a),
# MU.fd (the 3 MiB FD for the ESP dispatcher, extract-mu-fd.py), SHA256SUMS.
{
  lib,
  stdenv,
  python3,
  llvmPackages,
  nasm,
  libuuid,
  unzip,
  android-tools,
  which,
  git,
  symlinkJoin,
  sources,
  muSource,
  uefiImg,
  dtb,
}:
let
  py = python3.pkgs;
  edk2-pytool-library = py.buildPythonPackage rec {
    pname = "edk2-pytool-library";
    version = "0.23.18";
    format = "wheel";
    src = sources.edk2PytoolLibrary;
    dependencies = with py; [
      pyasn1
      pyasn1-modules
      cryptography
      joblib
      gitpython
      sqlalchemy
      pygount
    ];
    pythonImportsCheck = [ "edk2toollib" ];
  };
  edk2-pytool-extensions = py.buildPythonPackage rec {
    pname = "edk2-pytool-extensions";
    version = "0.31.4";
    format = "wheel";
    src = sources.edk2PytoolExtensions;
    dependencies = with py; [
      edk2-pytool-library
      pyyaml
      pefile
      semantic-version
      gitpython
      openpyxl
      xlsxwriter
      setuptools
    ];
    pythonImportsCheck = [ "edk2toolext" ];
  };
  # Mu-Silicium pip-requirements.txt
  python = python3.withPackages (ps: [
    edk2-pytool-library
    edk2-pytool-extensions
    ps.antlr4-python3-runtime
    ps.regex
    ps.pefile
    ps.coloredlogs
    ps.setuptools
  ]);

  # CLANGPDB (Mu_Basecore tools_def): ENV(CLANG_BIN) clang, lld-link,
  # llvm-lib, llvm-rc, ... all in one directory. The unwrapped clang: the
  # firmware is freestanding.
  clangBin = symlinkJoin {
    name = "mu-clangpdb-bin";
    paths = [
      llvmPackages.clang-unwrapped
      llvmPackages.lld
      llvmPackages.bintools-unwrapped
    ];
  };

  inherit (sources) oneCrypto;
in
stdenv.mkDerivation {
  pname = "mu-silicium-nx809j";
  version = "0-unstable-2026-10-27";
  dontUnpack = true;

  nativeBuildInputs = [
    python
    llvmPackages.clang
    llvmPackages.bintools
    nasm
    libuuid
    unzip
    android-tools
    which
    # build_uefi.py applies Resources/MuPatches with `git apply`
    git
  ];
  buildInputs = [ libuuid ];
  hardeningDisable = [ "all" ];

  # Built from the phone's proprietary UEFI drivers: never cached.
  preferLocalBuild = true;
  allowSubstitutes = false;

  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR
    export PYTHON_COMMAND=${python}/bin/python3
    cp -r ${muSource} mu
    cp -r ${sources.muNx809j} port
    chmod -R u+w mu port
    patchShebangs port mu/Mu_Basecore/BaseTools mu/BootShim
    top=$PWD/port

    # build.sh: our package, config and DTB inside the Mu tree
    mkdir -p mu/Platforms/ZTE
    cp -r port/nx809jPkg mu/Platforms/ZTE/nx809jPkg
    cp port/nx809j.toml mu/Resources/Configs/nx809j.toml
    cp ${dtb} mu/Platforms/ZTE/nx809jPkg/FdtBlob/kaanapali-nubia-nx809j.dtb
    cp ${dtb} mu/Resources/DTBs/nx809j.dtb

    # make-binaries.sh: the phone's drivers next to their .inf files
    sh port/make-binaries.sh ${uefiImg} $PWD/mu

    # External dependencies (see the header).
    bt=mu/Mu_Basecore/BaseTools
    make -C $bt/Source/C -j$NIX_BUILD_CORES
    d=$bt/Bin/Mu-Basetools_extdep
    mkdir -p $d/Linux-x86-64
    cp $bt/Source/C/bin/* $d/Linux-x86-64/
    echo 'version: v2026080000.0.1' > $d/extdep_state.yaml
    d=$bt/Bin/mu_nasm_extdep
    mkdir -p $d/Linux-x86-64
    ln -s ${nasm}/bin/nasm $d/Linux-x86-64/nasm
    echo 'version: 20016.1.1' > $d/extdep_state.yaml
    d=mu/Mu_Basecore/CryptoPkg/Binaries/onecrypto-bin_extdep
    mkdir -p $d
    unzip -q ${oneCrypto} -d $d
    echo 'version: 1.1.2' > $d/extdep_state.yaml

    export CLANG_BIN=${clangBin}/bin/
    export PATH=${clangBin}/bin:$PATH

    # build_uefi.py skips stuart_setup/stuart_update when Build/ exists.
    mkdir -p mu/Build
    (cd mu && python3 build_uefi.py -d nx809j -r RELEASE)

    # build.sh: the unsigned AVB hash footer that ABL wants on boot_a.
    cp mu/Mu-nx809j.img Mu-nx809j.img
    chmod u+w Mu-nx809j.img
    avbtool add_hash_footer \
      --image Mu-nx809j.img --partition_name boot \
      --partition_size 100663296 --algorithm NONE \
      --prop com.android.build.boot.os_version:16 \
      --prop com.android.build.boot.security_patch:2026-08-01
    python3 port/esp-dispatch/extract-mu-fd.py Mu-nx809j.img MU.fd
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp Mu-nx809j.img MU.fd $out/
    [ "$(stat -c %s $out/MU.fd)" = 3145728 ]
    # The FD the build wrote is the FD in the image.
    cmp $out/MU.fd mu/Build/nx809jPkg/RELEASE_CLANGPDB/FV/SILICIUM_UEFI.fd
    (cd $out && sha256sum Mu-nx809j.img MU.fd > SHA256SUMS)
    runHook postInstall
  '';

  # It carries the phone's proprietary drivers: it is built on the build host
  # (preferLocalBuild, no substitutes) and never pushed to a cache.
  meta = {
    description = "Mu-Silicium UEFI for the Nubia RedMagic 11 Pro (with the phone's own drivers)";
    platforms = lib.platforms.linux;
  };
}
