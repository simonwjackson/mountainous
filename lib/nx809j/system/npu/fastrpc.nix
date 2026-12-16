# Qualcomm's open FastRPC userspace (github.com/qualcomm/fastrpc, v1.0.10):
# libcdsprpc and the other libraries, the cdsprpcd listener and the
# fastrpc_test runner with upstream's calculator, hap_example and
# multithreading examples. nixpkgs has no fastrpc (2026-12-16).
#
# Differences from upstream's install:
#   - The DSP search path. Upstream looks for the shells and skeletons in
#     /usr/lib/rfsa/adsp and /usr/lib/dsp; here in the same directories
#     under /run/current-system/sw, where ../npu.nix links the CDSP's
#     stock files. The config base (conf.d, hexagon/<arch>) is
#     /run/current-system/sw/share/qcom.
#   - Upstream's units, udev rule and sysusers file are removed: its rule
#     also starts adsprpcd on the ADSP's node, which hexagonrpcd serves
#     here. ../npu.nix declares cdsprpcd, its rule and the group.
#   - The listeners (cdsprpcd, ...) dlopen their default listener library
#     by bare name, and the prebuilt test libraries (test/linux/*.so,
#     aarch64) need libcdsprpc.so.1; fastrpc_test sets LD_LIBRARY_PATH
#     only after the loader started. Both get a RUNPATH to this lib.
{
  lib,
  stdenv,
  autoreconfHook,
  pkg-config,
  libyaml,
  libbsd,
  src,
}:
stdenv.mkDerivation {
  pname = "fastrpc";
  version = "1.0.10";
  inherit src;

  nativeBuildInputs = [
    autoreconfHook
    pkg-config
  ];
  buildInputs = [
    libyaml
    libbsd
  ];

  postPatch = ''
    substituteInPlace src/Makefile.am \
      --replace-fail ';/usr/lib/rfsa/adsp;/usr/lib/dsp;' \
        ';/run/current-system/sw/lib/rfsa/adsp;/run/current-system/sw/lib/dsp;'
  '';

  configureFlags = [
    "--sbindir=${placeholder "out"}/bin"
    "--with-config-base-dir=/run/current-system/sw/share/qcom"
    "--with-systemdsystemunitdir=${placeholder "out"}/lib/systemd/system"
    "--with-udevrulesdir=${placeholder "out"}/lib/udev/rules.d"
    "--with-sysusersdir=${placeholder "out"}/lib/sysusers.d"
  ];

  enableParallelBuilding = true;

  postInstall = ''
    rm -r $out/lib/systemd $out/lib/udev $out/lib/sysusers.d
    find $out/lib -name '*.la' -delete
  '';

  postFixup = ''
    for f in $out/bin/*rpcd $out/lib/fastrpc_test/*.so; do
      patchelf --add-rpath $out/lib "$f"
    done
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    for f in bin/cdsprpcd bin/fastrpc_test lib/libcdsprpc.so.1 \
      lib/fastrpc_test/libcalculator.so lib/fastrpc_test/libhap_example.so \
      lib/fastrpc_test/libmultithreading.so share/fastrpc_test/v75/libcalculator_skel.so; do
      test -e $out/$f || { echo "missing $f"; exit 1; }
    done
    grep -q /run/current-system/sw/lib/rfsa/adsp $out/lib/libcdsprpc.so.1
  '';

  meta = {
    description = "Qualcomm FastRPC libraries, listeners and test programs";
    homepage = "https://github.com/qualcomm/fastrpc";
    license = lib.licenses.bsd3;
    platforms = [ "aarch64-linux" ];
    mainProgram = "fastrpc_test";
  };
}
