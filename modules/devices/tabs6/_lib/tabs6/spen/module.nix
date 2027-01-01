# The S Pen's driver (wacom_w9021.ko) alone, from the sources and the
# configuration of the given kernel, which has it switched off. So the kernel
# keeps its store path. Drop this when the patch is in perpetua.nix.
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
    cp "$obj/.config" before.config
    scripts/config --file "$obj/.config" --module TOUCHSCREEN_WACOM_W9021
    kmake olddefconfig
    # Nothing else may change: the module must fit the installed kernel.
    diff before.config "$obj/.config" | grep '^[<>]' > changed || true
    printf '%s\n' '< # CONFIG_TOUCHSCREEN_WACOM_W9021 is not set' '> CONFIG_TOUCHSCREEN_WACOM_W9021=m' | diff - changed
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
