# The video decoder's driver (qcom-iris.ko) alone, from the sources and the
# configuration of the given kernel, with the patches that wait for its next
# build. So the kernel keeps its store path. It lands in `updates`, which depmod
# prefers. Drop this when the patches are in perpetua.nix.
{ kernel, lib }:
let
  ko = "drivers/media/platform/qcom/iris/qcom-iris.ko";
  # Everything of the kernel's recipe before it compiles.
  prepare = lib.head (lib.splitString "kmake Image" kernel.buildPhase);
in
assert lib.hasInfix "kmake() {" prepare;
kernel.overrideAttrs {
  pname = "qcom-iris-gts6lwifi";
  outputs = [ "out" ];
  buildPhase = ''
    ${prepare}
    for patch in ${./iris-start.patch} ${./iris-idle.patch}; do
      git apply --whitespace=nowarn "$patch"
    done
    kmake modules_prepare
    # Without vmlinux modpost knows no symbol, and only warns. The check below
    # looks them up.
    kmake W=1 KBUILD_MODPOST_WARN=1 ${ko}
    mkdir -p "$out/lib/modules/${kernel.modDirVersion}/updates"
    llvm-strip --strip-debug "$obj/${ko}" -o "$out/lib/modules/${kernel.modDirVersion}/updates/qcom-iris.ko"
    # It must ask for nothing that the installed driver does not ask for, but for
    # what the running kernel exports.
    old=$(echo ${kernel}/lib/modules/${kernel.modDirVersion}/kernel/${ko}*)
    for name in $(comm -13 <(llvm-nm -u "$old" | sort) <(llvm-nm -u "$obj/${ko}" | sort) | sed 's/^ *U //'); do
      grep -q " __ksymtab_$name$" ${kernel}/System.map || { echo "not exported: $name" >&2; exit 1; }
      echo "also uses $name"
    done
  '';
}
