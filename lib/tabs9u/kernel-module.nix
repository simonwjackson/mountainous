# One module from outside the kernel's source, for the running kernel. The kernel is
# cross-built and has no tree for modules in its output, so this takes the kernel's
# own recipe up to the build: the same source, patches, configuration and compiler.
# That takes 2 to 4 minutes on x86_64 and does not build the kernel again.
#
#   name      the module, `name`.ko
#   folder    where `prepare` puts the sources and a Kbuild, in shell
#   uses      a module of the kernel whose symbols it needs, with what that one needs
#   install   more shell, for the licence
{ lib, kernel, name, version, folder, prepare, uses ? null, install ? "" }:
let
  marker = "kmake Image Image.gz";
  parts = lib.splitString marker kernel.buildPhase;
in
assert lib.assertMsg (lib.length parts > 1) "${name}: the kernel's recipe changed, no `${marker}` in it";
kernel.overrideAttrs (_: {
  pname = name;
  inherit version;
  __intentionallyOverridingVersion = true;
  name = "${name}-${version}-${kernel.modDirVersion}";
  outputs = [ "out" ];
  buildPhase = lib.head parts + ''
    kmake modules_prepare
    test "$(cat "$obj/include/config/kernel.release")" = ${kernel.modDirVersion}
    # The kernel has no module versions (CONFIG_MODVERSIONS), so the list of its
    # symbols is only for modpost's own check. The loader makes the same check.
    if grep -q '^CONFIG_MODVERSIONS=y' "$obj/.config"; then echo "needs Module.symvers"; exit 1; fi
    mkdir ${folder}
    ${prepare}
    kmake M="$PWD/${folder}" KBUILD_MODPOST_WARN=1 modules
    modinfo ${folder}/${name}.ko
    test "$(modinfo -F vermagic ${folder}/${name}.ko | cut -d' ' -f1)" = ${kernel.modDirVersion}

    # Every symbol that it needs must come from the kernel or one of its modules.
    mods=${kernel}/lib/modules/${kernel.modDirVersion}
    sed -n 's/^.* __ksymtab_//p' ${kernel}/System.map > exported
  '' + lib.optionalString (uses != null) ''
    for module in $(modprobe -d ${kernel} -S ${kernel.modDirVersion} -a --show-depends ${uses} | cut -d' ' -f2); do
      case $module in
        *.zst) zstdcat "$module" > module.ko ;;
        *) cp "$module" module.ko ;;
      esac
      llvm-nm module.ko | sed -n 's/^.* __ksymtab_//p' >> exported
    done
  '' + ''
    sort -u exported -o exported
    llvm-nm -u ${folder}/${name}.ko | sed 's/^ *[Uw] //' | sort -u > needed
    if comm -13 exported needed | grep .; then echo "the kernel does not export these"; exit 1; fi

    install -Dm644 ${folder}/${name}.ko -t "$out/lib/modules/${kernel.modDirVersion}/extra"
  '' + install;
  passthru = { };
})
