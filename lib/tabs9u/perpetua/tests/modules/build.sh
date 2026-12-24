#!/usr/bin/env bash
# Build the test modules for a finished Perpetua kernel, on aka.
#
#   build.sh KERNEL OUTPUT_DIR
#
# KERNEL is a store path of .#tabs9u-perpetua-kernel. The kernel has no module
# signatures and no symbol versions, so its configuration, its release name and
# the source of the warm tree (~/src/tabs9u-perpetua) are enough.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
kernel=$1 out=$(realpath -m "$2") work=~/src/tabs9u-perpetua
. "$work/envroot/env"
obj=$(mktemp -d "$work/modules.XXXXXX")
trap 'rm -rf "$obj"' EXIT
mkdir "$obj/kernel" "$obj/src"
cp "$here"/{Kbuild,touch_stress.c,gunyah_wdt_dev.c,gunyah_wdt_raw.c} "$here"/../../../sleep/sleep_guard.c "$work/linux/drivers/watchdog/gunyah_wdt.c" "$obj/src/"
kmake() {
  make -s -C "$work/linux" O="$obj/kernel" ARCH=arm64 LLVM=1 CC="$CC" HOSTCC="$HOSTCC" LOCALVERSION= \
    HOSTLDFLAGS="$HOSTLDFLAGS" HOSTCFLAGS="$HOSTCFLAGS" -j"${JOBS:-4}" "$@"
}
install -m644 "$kernel/config" "$obj/kernel/.config"
kmake olddefconfig
kmake modules_prepare
# A symbol that the kernel does not have must stop the build, not the tablet.
awk '$2 ~ /^[TDBRVWtdbr]$/ && $3 ~ /^__ksymtab_/ { sub("__ksymtab_", "", $3); print $3 }' "$kernel/System.map" |
  sort -u | awk '{ print "0x00000000\t" $1 "\tvmlinux\tEXPORT_SYMBOL_GPL\t" }' > "$obj/kernel/Module.symvers"
kmake M="$obj/src" modules
mkdir -p "$out"
release=$(ls "$kernel/lib/modules")
for module in "$obj"/src/*.ko; do
  llvm-strip --strip-debug "$module"
  modinfo -F vermagic "$module" | grep -q "^$release " || { echo "wrong release: $module"; exit 1; }
  install -m644 "$module" "$out/"
done
