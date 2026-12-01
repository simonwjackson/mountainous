# Write the NX809J ESP tree into a directory (image build). Reads store
# paths only; opens no device.
#
# Usage: nx809j-esp-stage <toplevel> <dir>
# Environment (set by the package): NX809J_DISPATCH (BOOTAA64.EFI),
# NX809J_MU_FD, NX809J_CANOE_ROOT (canoe.cfg, boot_a.efi + sidecars),
# NX809J_SYSTEMD_BOOT (systemd-bootaa64.efi), NX809J_DTB (path below dtbs/).
#
# Layout (the boot chain in ../README.md):
#   /canoe.cfg, /boot_a.efi{,.gm2p,.tzmap}  Canoe's boot root (BDS-esp)
#   /EFI/BOOT/BOOTAA64.EFI                 the dispatcher: Canoe's "Linux"
#                                          entry and Mu-Silicium's boot option
#   /nx809j/mu/MU.fd                       Mu-Silicium, loaded by the dispatcher
#                                          (dispatch.c mu_path)
#   /EFI/systemd/systemd-bootaa64.efi      started by the dispatcher under Mu
#                                          (dispatch.c sdboot_path)
#   /loader/loader.conf, /loader/entries/<host>.conf
#   /<host>/{Image,initrd,kaanapali-nubia-nx809j.dtb}   (NX809J_HOST, the hostname)
set -euo pipefail

die() { echo "nx809j-esp-stage: $*" >&2; exit 1; }
: "${NX809J_HOST:?}"
[ $# = 2 ] || die "usage: nx809j-esp-stage <toplevel> <dir>"
top=$1 root=$2
[ -e "$top/init" ] || die "$top is not a NixOS system"
[ -e "$top/kernel" ] || die "$top has no kernel"
dtb=$top/dtbs/$NX809J_DTB
[ -e "$dtb" ] || dtb=$(dirname "$(readlink -f "$top/kernel")")/dtbs/$NX809J_DTB
[ -e "$dtb" ] || die "no $NX809J_DTB for $top"

mkdir -p "$root/EFI/BOOT" "$root/EFI/systemd" "$root/nx809j/mu" "$root/loader/entries" "$root/$NX809J_HOST"
cp "$NX809J_CANOE_ROOT"/canoe.cfg "$NX809J_CANOE_ROOT"/boot_a.efi \
	"$NX809J_CANOE_ROOT"/boot_a.efi.gm2p "$NX809J_CANOE_ROOT"/boot_a.efi.tzmap "$root/"
cp "$NX809J_DISPATCH" "$root/EFI/BOOT/BOOTAA64.EFI"
cp "$NX809J_MU_FD" "$root/nx809j/mu/MU.fd"
cp "$NX809J_SYSTEMD_BOOT" "$root/EFI/systemd/systemd-bootaa64.efi"
cp "$top/kernel" "$root/$NX809J_HOST/Image"
cp "$dtb" "$root/$NX809J_HOST/$(basename "$NX809J_DTB")"
initrd=
if [ -e "$top/initrd" ]; then
	cp "$top/initrd" "$root/$NX809J_HOST/initrd"
	initrd="initrd /$NX809J_HOST/initrd"
fi

cat > "$root/loader/loader.conf" <<EOF
default $NX809J_HOST.conf
timeout 0
EOF
cat > "$root/loader/entries/$NX809J_HOST.conf" <<EOF
title NixOS ($NX809J_HOST)
version $(basename "$top")
linux /$NX809J_HOST/Image
$initrd
devicetree /$NX809J_HOST/$(basename "$NX809J_DTB")
options init=$top/init $(cat "$top/kernel-params")
EOF
sed -i '/^$/d' "$root/loader/entries/$NX809J_HOST.conf"
