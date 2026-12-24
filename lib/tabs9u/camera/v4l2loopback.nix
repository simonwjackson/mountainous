# v4l2loopback for the running kernel. The kernel is cross-built and has no tree for
# modules in its output, so this takes the kernel's own recipe up to the build:
# the same source, patches, configuration and compiler. That takes 2 to 4 minutes
# on x86_64 and does not build the kernel again.
{ lib, pkgs, kernel }:
let
  inherit (pkgs.linuxPackages.v4l2loopback) src version;
  marker = "kmake Image Image.gz";
  parts = lib.splitString marker kernel.buildPhase;
in
assert lib.assertMsg (lib.length parts > 1) "v4l2loopback: the kernel's recipe changed, no `${marker}` in it";
kernel.overrideAttrs (_: {
  pname = "v4l2loopback";
  inherit version;
  __intentionallyOverridingVersion = true;
  name = "v4l2loopback-${version}-${kernel.modDirVersion}";
  outputs = [ "out" ];
  buildPhase = lib.head parts + ''
    kmake modules_prepare
    test "$(cat "$obj/include/config/kernel.release")" = ${kernel.modDirVersion}
    # The kernel has no module versions (CONFIG_MODVERSIONS), so the list of its
    # symbols is only for modpost's own check. The loader makes the same check.
    if grep -q '^CONFIG_MODVERSIONS=y' "$obj/.config"; then echo "needs Module.symvers"; exit 1; fi
    mkdir loopback
    cp ${src}/v4l2loopback.c ${src}/v4l2loopback.h ${src}/v4l2loopback_formats.h loopback/
    echo 'obj-m := v4l2loopback.o' > loopback/Kbuild
    kmake M="$PWD/loopback" KBUILD_MODPOST_WARN=1 modules
    modinfo loopback/v4l2loopback.ko
    test "$(modinfo -F vermagic loopback/v4l2loopback.ko | cut -d' ' -f1)" = ${kernel.modDirVersion}

    # Every symbol that it needs must come from the kernel or one of its modules.
    mods=${kernel}/lib/modules/${kernel.modDirVersion}
    sed -n 's/^.* __ksymtab_//p' ${kernel}/System.map > exported
    for module in $(modprobe -d ${kernel} -S ${kernel.modDirVersion} -a --show-depends videodev | cut -d' ' -f2); do
      case $module in
        *.zst) zstdcat "$module" > module.ko ;;
        *) cp "$module" module.ko ;;
      esac
      llvm-nm module.ko | sed -n 's/^.* __ksymtab_//p' >> exported
    done
    sort -u exported -o exported
    llvm-nm -u loopback/v4l2loopback.ko | sed 's/^ *[Uw] //' | sort -u > needed
    if comm -13 exported needed | grep .; then echo "the kernel does not export these"; exit 1; fi

    install -Dm644 loopback/v4l2loopback.ko -t "$out/lib/modules/${kernel.modDirVersion}/extra"
    install -Dm644 ${src}/COPYING -t "$out/share/licenses/v4l2loopback"
  '';
  passthru = { };
})
