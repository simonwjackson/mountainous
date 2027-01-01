# The S Pen's driver (wacom_w9021.ko) alone, from the sources and the
# configuration of the given kernel, whose own one charges no pen and keeps the
# digitizer on with the screen off. It lands in `updates`, which depmod prefers.
# So the kernel keeps its store path. Drop this when the patch is in perpetua.nix.
{ kernel, lib }:
let
  ko = "drivers/input/touchscreen/wacom_w9021.ko";
  # Everything of the kernel's recipe before it compiles.
  prepare = lib.head (lib.splitString "kmake Image" kernel.buildPhase);
in
assert lib.hasInfix "kmake() {" prepare;
kernel.overrideAttrs {
  pname = "wacom-w9021-gts6lwifi";
  outputs = [ "out" ];
  buildPhase = ''
    ${prepare}
    git apply --whitespace=nowarn ${./w9021.patch}
    grep -qx CONFIG_TOUCHSCREEN_WACOM_W9021=m "$obj/.config"
    kmake modules_prepare
    # Without vmlinux modpost knows no symbol, and only warns. The check below
    # looks them up.
    kmake W=1 KBUILD_MODPOST_WARN=1 ${ko}
    for name in $(llvm-nm -u "$obj/${ko}" | sed 's/^ *U //'); do
      grep -q " __ksymtab_$name$" ${kernel}/System.map || { echo "not exported: $name" >&2; exit 1; }
    done
    mkdir -p "$out/lib/modules/${kernel.modDirVersion}/updates"
    llvm-strip --strip-debug "$obj/${ko}" -o "$out/lib/modules/${kernel.modDirVersion}/updates/wacom_w9021.ko"
  '';
}
