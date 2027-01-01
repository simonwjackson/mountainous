# The programs for the fingerprint reader EL721, from the port (packaging/libfprint,
# packaging/fingerprint-shim). Built like ../../../../_dsp-sensors/packages.nix. touch: the folder of
# the touch controller in /sys, for the driver.
{ pkgs, port, kernelHeaders, touch }:
let
  inherit (pkgs) lib;
  inherit (import ../../../../_dsp-sensors/cross.nix { inherit pkgs; }) stdenv cross;
  driver = "${port}/libfprint";
  qcbor = stdenv.mkDerivation {
    pname = "qcbor";
    version = "4ace462";
    src = cross.fetchFromGitHub {
      owner = "laurencelundblade";
      repo = "QCBOR";
      rev = "4ace4620d549f22c1163c5b00d3ae0c0dae1d207";
      hash = "sha256-EcnXPJJEJSidwkQGm/2zggh9bbI26S8XnZpAct7JUnA=";
    };
    nativeBuildInputs = [ cross.buildPackages.cmake ];
    cmakeFlags = [ "-DBUILD_SHARED_LIBS=OFF" "-DCMAKE_POSITION_INDEPENDENT_CODE=ON" ];
  };
  # Qualcomm's client for the secure world, as a static library.
  qcomtee = stdenv.mkDerivation {
    pname = "qcomtee-client";
    version = "736419e";
    src = cross.fetchFromGitHub {
      owner = "qualcomm";
      repo = "quic-teec";
      rev = "736419e25a2036aac3292a10a93e394a90750ca3";
      hash = "sha256-HVtw2RT3LxwcRifzX9XT7nNsWPCJesVbuAhjPSgscus=";
    };
    # The line counts in the port's patches are wrong; its build recounts them too.
    postPatch = ''
      git apply --recount ${driver}/patches/0002-qcomtee-expose-memory-fd.patch \
        ${driver}/patches/0003-qcomtee-register-dmabuf.patch
      grep -q qcomtee_memory_object_register_fd libqcomtee/src/objects/mem_obj.c
    '';
    nativeBuildInputs = with cross.buildPackages; [ cmake pkg-config gitMinimal ];
    cmakeFlags = [
      "-DBUILD_SHARED_LIBS=OFF"
      "-DCMAKE_POSITION_INDEPENDENT_CODE=ON"
      "-DQCBOR_DIR_HINT=${qcbor}"
    ];
  };
in
{
  inherit qcbor qcomtee;
  # Only the driver of this reader. Same version as the libfprint that fprintd of
  # nixpkgs links, so that fprintd can load this one instead (./fingerprint.nix).
  libfprint = stdenv.mkDerivation {
    pname = "libfprint-el721";
    inherit (pkgs.libfprint) version src;
    patches = [ ./libfprint-el721.patch ];
    postPatch = ''
      # Without the bindings for Python the tests stop at a loop with a mistake.
      sed -i "s/^    foreach driver_test: drivers_tests$/    foreach driver_test, info: drivers_tests/" tests/meson.build
      # C++ is only for one example.
      sed -i "1s/\[ 'c', 'cpp' \]/'c'/; /^cpp = /d; /language: 'cpp'/d; /^subdir('examples')/d" meson.build
      cp ${driver}/el721*.[ch] libfprint/drivers/
      substituteInPlace libfprint/drivers/el721.c \
        --replace-fail '"/sys/bus/i2c/devices/13-005d"' '"${touch}"'
      rm libfprint/drivers/*-test.c libfprint/drivers/*selftest.c libfprint/drivers/el721-secure-owner.c
      mkdir -p el721-qtee-deps/lib
      cp -r --no-preserve=mode ${qcomtee}/include el721-qtee-deps/include
      cp -r --no-preserve=mode ${qcbor}/include/. el721-qtee-deps/include/
      cp ${qcomtee}/lib/libqcomtee.a ${qcbor}/lib/libqcbor.a el721-qtee-deps/lib/
    '';
    nativeBuildInputs = with cross.buildPackages; [ meson ninja pkg-config glib python3 cross.mesonEmulatorHook ];
    buildInputs = with pkgs; [ gusb pixman glib libgudev openssl ];
    mesonFlags = [
      "-Ddrivers=el721"
      "-Ddoc=false"
      "-Dintrospection=false"
      "-Dinstalled-tests=false"
      "-Dgtk-examples=false"
      "-Dudev_rules=disabled"
      "-Dudev_hwdb=disabled"
    ];
  };
  # Holds the memory that the secure world keeps until the tablet restarts.
  secureOwner = stdenv.mkDerivation {
    name = "tabs9u-fingerprint-owner";
    dontUnpack = true;
    nativeBuildInputs = [ cross.buildPackages.pkg-config ];
    buildInputs = [ pkgs.glib ];
    buildPhase = ''
      mkdir -p include/uapi/linux
      cp ${kernelHeaders}/uapi/linux/spcom.h include/uapi/linux/
      $CC -std=c11 -Wall -O2 -Wno-unused-function ${driver}/el721-secure-owner.c -Iinclude \
        $($PKG_CONFIG --cflags --libs glib-2.0) -I${qcomtee}/include -I${qcbor}/include \
        ${qcomtee}/lib/libqcomtee.a ${qcbor}/lib/libqcbor.a -lpthread -o owner
    '';
    installPhase = "install -D owner $out/bin/tabs9u-fingerprint-owner";
  };
  # Three small libraries for Samsung's two daemons, which run on Android's C
  # library. So these must not need glibc, and import only what the port's do.
  shims = stdenv.mkDerivation {
    name = "tabs9u-fingerprint-shims";
    dontUnpack = true;
    hardeningDisable = [ "all" ];
    buildPhase = ''
      for pair in android-log-capture.c:liblog_capture.so vmmem-compat.c:libvmmem.so \
          hardware-legacy-compat.c:libhardware_legacy.so; do
        $CC -std=c11 -Wall -Wextra -O2 -fPIC -shared -nostdlib -fno-stack-protector -fno-builtin \
          -fno-asynchronous-unwind-tables -Wl,-soname,"''${pair#*:}" -Wl,--hash-style=both \
          -Wl,-z,relro,-z,now "${port}/fingerprint-shim/''${pair%%:*}" -o "''${pair#*:}"
        if $READELF -d "''${pair#*:}" | grep NEEDED; then exit 1; fi
      done
      imports=$($READELF -W --dyn-syms *.so | awk '$7 == "UND" && $8 != "" { print $8 }' | sort -u | tr '\n' ' ')
      [ "$imports" = "vsnprintf write " ] || { echo "unexpected imports: $imports"; exit 1; }
    '';
    installPhase = "mkdir -p $out/lib; cp *.so $out/lib/";
    dontFixup = true;
  };
}
