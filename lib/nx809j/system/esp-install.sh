# Install a system generation on the mounted ESP: the boot.loader
# installHook (boot.nix). switch-to-configuration boot|switch runs it with the
# new toplevel as $1. NX809J_HOST is the hostname; the entry is named for it.
#
# It writes only what belongs to one system, as ../esp/nx809j-esp-stage.sh
# lays it out for the image:
#   /<host>/{Image,initrd,kaanapali-nubia-nx809j.dtb}
#   /loader/entries/<host>.conf
#   the `default` line of /loader/loader.conf
# and never touches the boot chain on the same partition: canoe.cfg,
# boot_a.efi*, EFI/BOOT/BOOTAA64.EFI (the Mu-Silicium dispatcher), nx809j/mu,
# EFI/systemd. NixOS's systemd-boot installer is not used: it would replace
# EFI/BOOT/BOOTAA64.EFI.
#
# Each file is written next to its target and renamed over it, so a failure
# leaves the previous generation's file in place. After a rename of the host
# (tsurugi -> asama, 2026-12-01) the old entry stays until the new one and the
# new default are written and synced; only then are the other hosts' NixOS
# entries removed. The ESP never lacks a bootable default.
set -euo pipefail

top=${1:?usage: nx809j-esp-install <toplevel>}
esp=${NX809J_ESP:-/boot}
dtb_rel=${NX809J_DTB:?}
host=${NX809J_HOST:?}

die() { echo "nx809j-esp-install: $*" >&2; exit 1; }
case $host in *[!a-z0-9-]* | '') die "bad host name: $host" ;; esac
[ -e "$top/init" ] || die "$top is not a NixOS system"
[ -e "$top/kernel" ] || die "$top has no kernel"
# NX809J_ESP_TEST=1: a staged copy of the ESP in a directory (the check).
[ "${NX809J_ESP_TEST:-}" = 1 ] || mountpoint -q "$esp" || die "$esp is not mounted (the esp partition)"
# The ESP the image made: the dispatcher and Canoe's root.
[ -e "$esp/EFI/BOOT/BOOTAA64.EFI" ] && [ -e "$esp/canoe.cfg" ] && [ -e "$esp/loader/loader.conf" ] ||
	die "$esp does not hold the NX809J boot chain; refusing to write it"

dtb=$top/dtbs/$dtb_rel
[ -e "$dtb" ] || dtb=$(dirname "$(readlink -f "$top/kernel")")/dtbs/$dtb_rel
[ -e "$dtb" ] || die "no $dtb_rel for $top"

put() { # put <source> <target under $esp>
	mkdir -p "$(dirname "$esp/$2")"
	cp "$1" "$esp/$2.new"
	sync "$esp/$2.new"
	mv "$esp/$2.new" "$esp/$2"
}

put "$top/kernel" "$host/Image"
put "$dtb" "$host/$(basename "$dtb_rel")"
initrd=
if [ -e "$top/initrd" ]; then
	put "$top/initrd" "$host/initrd"
	initrd="initrd /$host/initrd"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
	echo "title NixOS ($host)"
	echo "version $(basename "$top")"
	echo "linux /$host/Image"
	[ -z "$initrd" ] || echo "$initrd"
	echo "devicetree /$host/$(basename "$dtb_rel")"
	echo "options init=$top/init $(cat "$top/kernel-params")"
} >"$tmp/entry"
put "$tmp/entry" "loader/entries/$host.conf"

# The default: replace only the `default` line, keep the rest (timeout 0).
{
	echo "default $host.conf"
	grep -v '^default[[:space:]]' "$esp/loader/loader.conf" || true
} >"$tmp/loader.conf"
put "$tmp/loader.conf" loader/loader.conf
sync

# Now the new entry is the default and on disk: drop entries this hook wrote
# for another host name (title "NixOS (<name>)") and their directories.
for e in "$esp"/loader/entries/*.conf; do
	[ -e "$e" ] || continue
	name=$(basename "$e" .conf)
	[ "$name" != "$host" ] || continue
	grep -qx "title NixOS ($name)" "$e" || continue
	case $name in *[!a-z0-9-]* | '') continue ;; esac
	rm -f "$e"
	rm -rf "${esp:?}/$name"
	echo "nx809j-esp-install: removed the old $name entry"
done
sync
echo "nx809j-esp-install: $esp now boots $top as $host"
